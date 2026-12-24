import ClaudeEngine
import Foundation

/// Follows a CLI transcript, keeping the main thread reduced through its last complete line.
/// A replaced or truncated file starts a new checkpoint. A partial line is retried on the next write.
public struct TranscriptHistoryReader: Sendable {
  private struct Agent: Sendable {
    var meta: SubagentMetadata
    var cursor = HistoryCursor()
    var entries: [Transcript.HistoryEntry] = []
    var tail: [Transcript.HistoryEntry] = []
    /// How many of `entries` the reduced history holds.
    var applied = 0
  }

  private struct MainThread: Sendable {
    var transcript = Transcript()
    var stopped = false
    var waiting: Set<String> = []

    mutating func apply(_ entries: [Transcript.HistoryEntry]) {
      for entry in entries {
        if entry.opensTurn { transcript.endTurn() }

        if let message = entry.message {
          let read = transcript.apply(message)

          if let handback = Handback(origin: message.origin) {
            waiting.remove(handback.agentId)
          } else {
            for notice in read?.notices ?? [] {
              guard let summary = notice.summary else { continue }

              if EnglishMarkers.isWaitingOnBackgroundWork(summary) {
                waiting.insert(notice.taskId)
              } else {
                waiting.remove(notice.taskId)
              }
            }
          }
        }

        stopped = entry.endsTurn
      }
    }
  }

  private struct Ownership: Equatable, Sendable {
    let leavesLastTurnOpen: Bool
    let keepsAgentsActive: Bool
  }

  private var file: URL?
  private var cursor = HistoryCursor()
  private var main = MainThread()
  /// The main thread with the complete lines of every agent whose Agent call it holds, so a read applies only what is new.
  private var reduced = MainThread()
  private var mainTail: [Transcript.HistoryEntry] = []
  private var agents: [URL: Agent] = [:]
  private var ownership: Ownership?
  private var forkPoint: String?
  private var forkDate: Date?
  private var branches = TranscriptBranches()
  /// The turns the main thread holds, as indices into the branches' prompts. A later read only adds to them.
  private var shown: [Int] = []
  /// A prompt on the branch to read, when it is not the newest.
  private var pin: String?

  /// Makes a reader that has read nothing yet.
  public init() {}

  /// The history of `file` up to and including the message `messageId`, which a fork at that message starts with.
  /// The CLI writes a fork's own transcript only with its first prompt.
  public static func read(_ file: URL, through messageId: String) throws -> Transcript {
    var reader = TranscriptHistoryReader()
    reader.forkPoint = messageId
    return try reader.update(file, ownership: Ownership(leavesLastTurnOpen: false, keepsAgentsActive: false)) ?? Transcript()
  }

  /// Reads the newest branch, or the one that holds the prompt with the uuid `branch`. Returns nil when the files and the owner's
  /// state have stayed the same since the last read.
  public mutating func read(_ file: URL, branch: String? = nil, leavesLastTurnOpen: Bool, keepsAgentsActive: Bool) throws -> Transcript? {
    var updated = self.file == file && pin == branch ? self : TranscriptHistoryReader()
    updated.pin = branch
    let transcript = try updated.update(file, ownership: Ownership(leavesLastTurnOpen: leavesLastTurnOpen, keepsAgentsActive: keepsAgentsActive))
    self = updated
    return transcript
  }

  private mutating func update(_ file: URL, ownership: Ownership) throws -> Transcript? {
    var changed = self.ownership != ownership
    // Set when the reduced history holds lines that are gone, so it starts again from the main thread.
    var rebuilds = false

    if let batch = try cursor.read(file, parent: nil) {
      if batch.replacesFile {
        main = MainThread()
        branches = TranscriptBranches()
        shown = []
      }

      var entries = batch.entries
      var tail = batch.tail

      if let forkPoint {
        entries += tail
        tail = []
        guard let end = entries.firstIndex(where: { $0.message?.uuid == forkPoint }) else { throw EngineError.forkPointMissing(messageId: forkPoint) }

        entries = Array(entries[...end])
        forkDate = entries[end].message?.timestamp
      }

      let turns = branches.index(entries)
      // A fork shows the turns its last message follows, which need not be the file's newest.
      let path = branches.path(to: forkPoint == nil ? branches.leaf(pin: pin) : turns.last ?? nil)

      // A prompt sent again from an earlier point takes the place of turns already reduced, so the file is read again from its start.
      guard path.starts(with: shown) else {
        cursor = HistoryCursor()
        return try update(file, ownership: ownership)
      }

      shown = path
      let kept = branches.shown(entries, in: turns, on: path)
      main.apply(kept)

      // The last line may still be in the writing. It shows once whole, but takes its place among the turns only with its newline,
      // so one that would start another branch waits for that.
      var ahead = branches
      let tailTurns = ahead.index(tail)
      let tailPath = ahead.path(to: ahead.leaf(pin: pin))
      mainTail = tailPath.starts(with: path) ? ahead.shown(tail, in: tailTurns, on: tailPath) : []

      rebuilds = batch.replacesFile || forkPoint != nil

      if !rebuilds { reduced.apply(kept) }

      changed = true
    }

    let folder = file.deletingPathExtension().appending(path: "subagents")
    let files = FileManager.default.fileExists(atPath: folder.path)
      ? try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }
      : []
    var fresh: [URL: Agent] = [:]

    for agentFile in files {
      guard let meta = SubagentMetadata.read(for: agentFile), let parent = meta.toolUseId else { continue }

      var agent = agents[agentFile].flatMap { $0.meta.toolUseId == parent ? $0 : nil } ?? Agent(meta: meta)

      if let batch = try agent.cursor.read(agentFile, parent: parent) {
        if batch.replacesFile {
          rebuilds = rebuilds || agent.applied > 0
          agent.entries = []
          agent.applied = 0
        }

        agent.entries += batch.entries
        agent.tail = batch.tail
        changed = true
      }

      changed = changed || agent.meta.spawnDepth != meta.spawnDepth || agent.meta.finished != meta.finished
      agent.meta = meta
      fresh[agentFile] = agent
    }

    changed = changed || Set(fresh.keys) != Set(agents.keys)
    rebuilds = rebuilds || agents.contains { file, old in old.applied > 0 && fresh[file]?.applied != old.applied }
    agents = fresh
    self.file = file
    self.ownership = ownership

    if rebuilds {
      reduced = main
      for file in agents.keys { agents[file]?.applied = 0 }
    }

    let ordered = agents.sorted { left, right in
      let leftDepth = left.value.meta.spawnDepth ?? 0
      let rightDepth = right.value.meta.spawnDepth ?? 0
      return leftDepth == rightDepth ? left.key.path < right.key.path : leftDepth < rightDepth
    }
    let pending = ordered.filter { $0.value.applied < $0.value.entries.count }.map { ($0.key, $0.value.meta.toolUseId, Array($0.value.entries[$0.value.applied...])) }

    for file in Self.apply(pending, to: &reduced.transcript, forkDate: forkDate) {
      let count = agents[file]?.entries.count ?? 0
      agents[file]?.applied = count
    }

    guard changed else { return nil }

    var snapshot = reduced
    snapshot.apply(mainTail)
    snapshot.transcript.promptVersions = branches.versions(on: shown)
    snapshot.transcript.earlierVersionPrompt = forkPoint == nil ? branches.firstOffNewestBranch(on: shown) : nil

    if !ownership.leavesLastTurnOpen || snapshot.stopped { snapshot.transcript.endTurn() }

    let unapplied = ordered.compactMap { file, _ in agents[file].map { (file, $0.meta.toolUseId, Array($0.entries[$0.applied...]) + $0.tail) } }
    Self.apply(unapplied, to: &snapshot.transcript, forkDate: forkDate)

    for agent in agents.values {
      if agent.meta.finished == true, let index = snapshot.transcript.tasks.firstIndex(where: { $0.id == agent.meta.toolUseId }), snapshot.transcript.tasks[index].status.isActive, !snapshot.waiting.contains(snapshot.transcript.tasks[index].taskId ?? "") {
        snapshot.transcript.tasks[index].status = .completed
        snapshot.transcript.tasks[index].settleEnd(at: snapshot.transcript.tasks[index].messages.last?.timestamp)
        snapshot.transcript.tasks[index].revision = UUID()
      }
    }

    if !ownership.leavesLastTurnOpen, !ownership.keepsAgentsActive { snapshot.transcript.stopActiveTasks() }

    return snapshot.transcript
  }

  /// Applies each agent's lines once `transcript` holds the Agent call that started it, which may sit in another agent's lines. An agent
  /// whose call never shows stays out, as does all of a fork's agents' work after the fork's date. Returns the agents applied.
  @discardableResult
  private static func apply(_ agents: [(file: URL, toolUseId: String?, entries: [Transcript.HistoryEntry])], to transcript: inout Transcript, forkDate: Date?) -> Set<URL> {
    var applied: Set<URL> = []
    var progressed = true

    while progressed {
      progressed = false

      for agent in agents where !applied.contains(agent.file) && transcript.tasks.contains(where: { $0.id == agent.toolUseId }) {
        for case let message? in agent.entries.map(\.message) {
          if let forkDate, let date = message.timestamp, date > forkDate { break }

          transcript.apply(message)
        }

        applied.insert(agent.file)
        progressed = true
      }
    }

    return applied
  }
}

/// Byte position and identity of the part of a JSONL file that has been consumed.
private struct HistoryCursor: Sendable {
  struct Batch {
    var entries: [Transcript.HistoryEntry]
    var tail: [Transcript.HistoryEntry]
    var replacesFile: Bool
  }

  private struct Stamp: Equatable, Sendable {
    var device: dev_t
    var inode: ino_t
    var size: UInt64
    var seconds: Int
    var nanoseconds: Int

    init(_ handle: FileHandle) throws {
      var attributes = stat()
      guard fstat(handle.fileDescriptor, &attributes) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

      device = attributes.st_dev
      inode = attributes.st_ino
      size = UInt64(attributes.st_size)
      seconds = attributes.st_mtimespec.tv_sec
      nanoseconds = attributes.st_mtimespec.tv_nsec
    }
  }

  private var stamp: Stamp?
  private var offset: UInt64 = 0
  private var firstLine = 1
  private var marksTurns = false
  private var beginning = Data()
  private var boundary = Data()

  mutating func read(_ file: URL, parent: String?) throws -> Batch? {
    let handle = try FileHandle(forReadingFrom: file)
    defer {
      do {
        try handle.close()
      } catch {
        log.error("Transcript \(file.path, privacy: .public) not closed: \(error.localizedDescription, privacy: .public)")
      }
    }

    let current = try Stamp(handle)
    guard current != stamp else { return nil }

    var appends = stamp.map { $0.device == current.device && $0.inode == current.inode && $0.size < current.size } == true

    if appends, offset > 0 {
      let head = try handle.read(upToCount: beginning.count)
      try handle.seek(toOffset: offset - UInt64(boundary.count))
      let seam = try handle.read(upToCount: boundary.count)
      appends = head == beginning && seam == boundary
    }

    try handle.seek(toOffset: appends ? offset : 0)
    var data = try handle.read(upToCount: Int(current.size - (appends ? offset : 0))) ?? Data()
    let marker = Data(#""turnPosition":"#.utf8)
    var hasMarkers = (appends && marksTurns) || data.range(of: marker) != nil

    if appends, !marksTurns, hasMarkers, parent == nil {
      appends = false
      try handle.seek(toOffset: 0)
      data = try handle.read(upToCount: Int(current.size)) ?? Data()
      hasMarkers = data.range(of: marker) != nil
    }

    if !appends {
      offset = 0
      firstLine = 1
      beginning = Data(data.prefix(256))
      boundary = Data()
    }

    let lineEnd = data.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? data.startIndex
    let complete = data[..<lineEnd]
    let entries = try Transcript.historyMessages(complete, file: file, firstLine: firstLine, parentToolUseId: parent, marksTurns: hasMarkers)
    let nextLine = firstLine + complete.count(where: { $0 == UInt8(ascii: "\n") })
    // The CLI may be partway through writing the last line. One that is not whole JSON yet is read again with the next append.
    let rest = data[lineEnd...]
    var isPartial = false

    if rest.contains(where: { !Character(UnicodeScalar($0)).isWhitespace }) {
      do {
        _ = try JSONSerialization.jsonObject(with: rest)
      } catch {
        isPartial = true
      }
    }

    let tail = isPartial ? [] : try Transcript.historyMessages(rest, file: file, firstLine: nextLine, parentToolUseId: parent, marksTurns: hasMarkers)

    offset += UInt64(complete.count)
    firstLine = nextLine
    marksTurns = hasMarkers
    boundary = Data((boundary + complete.suffix(256)).suffix(256))
    stamp = current
    return Batch(entries: entries, tail: tail, replacesFile: !appends)
  }
}
