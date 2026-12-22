import ClaudeEngine
import Foundation

extension Transcript {
  /// Reads the CLI transcript and its subagent files as a standalone snapshot.
  public init(contentsOf sessionFile: URL, leavesLastTurnOpen: Bool = false, keepsAgentsActive: Bool = false) throws {
    var reader = TranscriptHistoryReader()
    self = try reader.read(sessionFile, leavesLastTurnOpen: leavesLastTurnOpen, keepsAgentsActive: keepsAgentsActive) ?? Transcript()
  }

  struct HistoryEntry: Sendable {
    /// Nil for a line that only marks where a turn ended, or only links the lines around it.
    var message: Message?
    var opensTurn = false
    var endsTurn = false
    /// The line's place in the main transcript's chain: its own uuid and the uuid of the line it follows.
    var uuid: String?
    var parent: String?

    /// A line with nothing to show, kept for its place in the chain.
    var isLinkOnly: Bool { message == nil && !endsTurn }
  }

  /// Whether a main transcript's line opens a turn: by its `turnPosition`, or by its `origin` in a file an older CLI wrote without positions.
  static func opensTurn(type: String?, hasTurnPosition: Bool, origin: String?, marksTurns: Bool) -> Bool {
    type == "user" && (marksTurns ? hasTurnPosition : origin != nil)
  }

  /// Parses and decodes a transcript's lines, which is pure per line, and returns the messages in file order. A read someone waits
  /// on runs across every core; one at utility priority or below, such as search indexing, runs on its own thread, because Spotlight
  /// can ask for thousands of transcripts again at once and a parallel parse of each kept every core busy for minutes.
  static func historyMessages(_ data: Data, file: URL, firstLine: Int, parentToolUseId: String?, marksTurns: Bool) throws -> [HistoryEntry] {
    let data = Data(data)
    let lines = lineRanges(data)
    var results = [Result<HistoryEntry?, any Error>](repeating: .success(nil), count: lines.count)
    let parse = { (index: Int) in Result { try historyMessage(data[lines[index].range], parentToolUseId: parentToolUseId, marksTurns: marksTurns) } }

    if Task.currentPriority <= .utility {
      for index in lines.indices { results[index] = parse(index) }
    } else {
      results.withUnsafeMutableBufferPointer { buffer in
        nonisolated(unsafe) let buffer = buffer
        DispatchQueue.concurrentPerform(iterations: lines.count) { index in buffer[index] = parse(index) }
      }
    }

    return try zip(lines, results).compactMap { line, result in
      do {
        return try result.get()
      } catch {
        throw WorkspaceError.historyLine(file: file.path, line: firstLine + line.number - 1, reason: String(describing: error))
      }
    }
  }

  /// Byte ranges and 1-based numbers of the non-empty lines. `memchr` finds newlines far faster than `Data.split`,
  /// which walks bytes through the generic Collection API and took a third of the load time.
  private static func lineRanges(_ data: Data) -> [(range: Range<Int>, number: Int)] {
    data.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress else { return [] }
      var lines: [(range: Range<Int>, number: Int)] = []
      var start = 0
      var number = 1

      while start < buffer.count {
        let end = memchr(base + start, Int32(UInt8(ascii: "\n")), buffer.count - start).map { UnsafeRawPointer($0) - base } ?? buffer.count
        if end > start { lines.append((start..<end, number)) }
        start = end + 1
        number += 1
      }

      return lines
    }
  }

  private static let requestRecordPrefix = Data(#"{"type":"api-request"#.utf8)

  /// Reshapes a transcript line into the stream-json frame the CLI would have sent. Nil for lines that are not messages,
  /// a compaction's boundary, a turn's duration and the notice lines aside, and for compaction summaries, which the CLI wrote for the model, not the user.
  /// `opensTurn` marks a main-thread prompt, where the previous turn ends: a line with `turnPosition`, or with `origin` in a file that has no `turnPosition`.
  /// `endsTurn` marks the stop hooks' summary, which the CLI writes when a main-thread turn stops.
  /// A line that is not JSON even after repairing lone surrogates is skipped, as the CLI skips it: one cut off while another process
  /// is still writing it, or the fragment a crash left behind, which the next resume's first line then runs into.
  /// A main transcript's line that is no message still comes back when it has a uuid, since later lines follow it by that uuid.
  private static func historyMessage(_ data: Data, parentToolUseId: String?, marksTurns: Bool) throws -> HistoryEntry? {
    // The CLI's records of its API requests are never messages and can be a sixth of a transcript's bytes, so they are not parsed.
    if data.starts(with: requestRecordPrefix) { return nil }

    var data = data
    let line: JSONValue

    do {
      line = try JSONValue(parsing: data)
    } catch {
      guard let repaired = JSONValue.repairingLoneSurrogates(data) else { return nil }

      do {
        line = try JSONValue(parsing: repaired)
      } catch {
        return nil
      }

      data = repaired
    }

    let entry = try historyEntry(line, data: data, parentToolUseId: parentToolUseId, marksTurns: marksTurns)
    guard parentToolUseId == nil, let uuid = line["uuid"]?.string else { return entry }

    var linked = entry ?? HistoryEntry()
    linked.uuid = uuid
    // A compaction's boundary starts a chain of its own and names the line it follows apart.
    linked.parent = line["parentUuid"]?.string ?? line["logicalParentUuid"]?.string
    return linked
  }

  private static func historyEntry(_ line: JSONValue, data: Data, parentToolUseId: String?, marksTurns: Bool) throws -> HistoryEntry? {
    if parentToolUseId == nil, line["type"]?.string == "system", line["subtype"]?.string == "stop_hook_summary" { return HistoryEntry(endsTurn: true) }
    if parentToolUseId == nil, line["type"]?.string == "system", line["subtype"]?.string == "compact_boundary" { return HistoryEntry(message: try Message.decode(line, from: data)) }

    // A turn's duration and the lines that show as notices.
    if parentToolUseId == nil, let type = line["type"]?.string == "system" ? line["subtype"]?.string : line["type"]?.string, type == "turn_duration" || Transcript.noticeTypes.contains(type) {
      return HistoryEntry(message: try Message.decode(line, from: data))
    }

    // A message the user sent while a turn ran, a task's notice, or a subagent's hand-back, is kept only as an attachment line;
    // it reads as the echo of a prompt taken mid-turn.
    if let queued = line["attachment"], line["type"]?.string == "attachment", queued["type"]?.string == "queued_command" {
      let isNotice = queued["commandMode"]?.string == "task-notification"
      let isHandback = queued["origin"]?["handback"]?.bool == true
      guard parentToolUseId == nil, isQueuedHumanPrompt(queued) || isNotice || isHandback, let prompt = queued["prompt"] else { return nil }

      let frame: JSONValue = ["type": "user", "message": ["role": "user", "content": prompt], "uuid": line["uuid"] ?? .null, "timestamp": line["timestamp"] ?? .null, "parent_tool_use_id": .null, "isReplay": true, "turnOrigin": isNotice ? "task_notification" : isHandback ? "peer" : "human", "origin": queued["origin"] ?? .null]
      return HistoryEntry(message: try Message.decode(frame, from: try frame.encoded()))
    }

    // A subagent's hand-back is a meta prompt, but it opens a turn the desktop app shows as a message from that subagent.
    let isHandback = line["origin"]?["handback"]?.bool == true
    guard var fields = line.object, ["user", "assistant"].contains(line["type"]?.string), line["isMeta"]?.bool != true || isHandback, line["isCompactSummary"]?.bool != true else { return nil }
    // Older CLIs kept subagent lines in the main file with nothing linking them to their Agent call.
    if parentToolUseId == nil, line["isSidechain"]?.bool == true { return nil }
    // A fork's file opens with the Agent call that started it and that call's result, which belong to its parent.
    if let parentToolUseId, line["message"]?["content"]?.array?.contains(where: { $0["id"]?.string == parentToolUseId || $0["tool_use_id"]?.string == parentToolUseId }) == true { return nil }

    let origin = line["origin"]?["kind"]?.string
    let opensTurn = parentToolUseId == nil && Transcript.opensTurn(type: line["type"]?.string, hasTurnPosition: line["turnPosition"] != nil, origin: origin, marksTurns: marksTurns)
    fields["parent_tool_use_id"] = parentToolUseId.map(JSONValue.string) ?? .null
    fields["tool_use_result"] = line["toolUseResult"]
    if opensTurn { fields["isReplay"] = true }
    // Older lines name the origin `task-notification` where `turnOrigin` says `task_notification`.
    if opensTurn, line["turnOrigin"] == nil, let origin { fields["turnOrigin"] = .string(origin.replacingOccurrences(of: "-", with: "_")) }

    let frame = JSONValue.object(fields)
    // Typed models decode from the saved bytes, which already match them on the main thread.
    // A subagent's parent id exists only in the reshaped frame, so those lines decode from it.
    return HistoryEntry(message: try Message.decode(frame, from: parentToolUseId == nil ? data : try frame.encoded()), opensTurn: opensTurn)
  }
}

/// A prompt the user sent mid-turn. The CLI sets `humanTurn` only on some of them, and none from 2.1.327 carry an origin,
/// so the human is whoever sent a prompt-mode command that no peer, coordinator or task claims.
func isQueuedHumanPrompt(_ queued: JSONValue) -> Bool {
  queued["commandMode"]?.string == "prompt" && (queued["origin"]?["kind"]?.string ?? "human") == "human"
}
