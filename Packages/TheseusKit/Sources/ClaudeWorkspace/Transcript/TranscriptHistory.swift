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
    guard let line = try TranscriptLine.decode(data) else { return nil }

    let entry = historyEntry(line, parentToolUseId: parentToolUseId, marksTurns: marksTurns)
    guard parentToolUseId == nil, let uuid = line.uuid else { return entry }

    var linked = entry ?? HistoryEntry()
    linked.uuid = uuid
    // A compaction's boundary starts a chain of its own and names the line it follows apart.
    linked.parent = line.parentUuid ?? line.logicalParentUuid
    return linked
  }

  private static func historyEntry(_ line: TranscriptLine, parentToolUseId: String?, marksTurns: Bool) -> HistoryEntry? {
    if parentToolUseId == nil, line.type == "system", line.subtype == "stop_hook_summary" { return HistoryEntry(endsTurn: true) }
    // A compaction's boundary, a turn's duration and the lines that show as notices.
    if line.isNoticeLike { return parentToolUseId == nil ? HistoryEntry(message: line.message) : nil }

    // A message the user sent while a turn ran, a task's notice, or a subagent's hand-back, is kept only as an attachment line;
    // it reads as the echo of a prompt taken mid-turn.
    if let queued = line.attachment, line.type == "attachment", queued.type == "queued_command" {
      let isNotice = queued.commandMode == "task-notification"
      let isHandback = queued.origin?["handback"]?.bool == true
      guard parentToolUseId == nil, queued.isHumanPrompt || isNotice || isHandback, let prompt = queued.prompt else { return nil }

      let turnOrigin = isNotice ? "task_notification" : isHandback ? "peer" : "human"
      return HistoryEntry(message: Message(kind: .user(UserMessage(content: prompt)), uuid: line.uuid, timestamp: line.timestamp.flatMap(Message.date), isReplay: true, turnOrigin: turnOrigin, origin: queued.origin))
    }

    // A subagent's hand-back is a meta prompt, but it opens a turn the desktop app shows as a message from that subagent.
    let isHandback = line.origin?["handback"]?.bool == true
    guard var message = line.message, line.type == "user" || line.type == "assistant", !line.isMeta || isHandback, !line.isCompactSummary else { return nil }
    // Older CLIs kept subagent lines in the main file with nothing linking them to their Agent call.
    if parentToolUseId == nil, line.isSidechain { return nil }
    // A fork's file opens with the Agent call that started it and that call's result, which belong to its parent.
    if let parentToolUseId, message.toolIds.contains(parentToolUseId) { return nil }

    let origin = line.origin?["kind"]?.string
    let opensTurn = parentToolUseId == nil && Transcript.opensTurn(type: line.type, hasTurnPosition: line.hasTurnPosition, origin: origin, marksTurns: marksTurns)
    message.parentToolUseId = parentToolUseId
    if opensTurn { message.isReplay = true }
    // Older lines name the origin `task-notification` where `turnOrigin` says `task_notification`.
    if opensTurn, message.turnOrigin == nil, let origin { message.turnOrigin = origin.replacingOccurrences(of: "-", with: "_") }

    return HistoryEntry(message: message, opensTurn: opensTurn)
  }
}

/// The fields of a transcript line that decide what it becomes, read in the same pass that decodes its message.
private struct TranscriptLine: Decodable {
  /// A message queued mid-turn, from an `attachment` line.
  struct Queued: Decodable {
    let type: String?
    let commandMode: String?
    let origin: JSONValue?
    let prompt: [ContentBlock]?

    private enum CodingKeys: String, CodingKey {
      case type, commandMode, origin, prompt
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      type = try container.decodeIfPresent(String.self, forKey: .type)
      commandMode = try container.decodeIfPresent(String.self, forKey: .commandMode)
      origin = try container.decodeIfPresent(JSONValue.self, forKey: .origin)
      guard type == "queued_command" else { prompt = nil; return }

      do {
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt).map { [.text($0)] }
      } catch DecodingError.typeMismatch {
        prompt = try container.decodeIfPresent([ContentBlock].self, forKey: .prompt)
      }
    }

    /// A prompt the user sent mid-turn. The CLI sets `humanTurn` only on some of them, and none from 2.1.327 carry an origin,
    /// so the human is whoever sent a prompt-mode command that no peer, coordinator or task claims.
    var isHumanPrompt: Bool { commandMode == "prompt" && (origin?["kind"]?.string ?? "human") == "human" }
  }

  let type: String?
  let subtype: String?
  let uuid: String?
  let parentUuid: String?
  let logicalParentUuid: String?
  let timestamp: String?
  let origin: JSONValue?
  let hasTurnPosition: Bool
  let isMeta: Bool
  let isCompactSummary: Bool
  let isSidechain: Bool
  let attachment: Queued?
  /// Decoded only for the line types that can become a message.
  let message: Message?

  private enum CodingKeys: String, CodingKey {
    case type, subtype, uuid, parentUuid, logicalParentUuid, timestamp, origin, turnPosition, isMeta, isCompactSummary, isSidechain, attachment
  }

  var isNoticeLike: Bool { Self.isNoticeLike(type: type, subtype: subtype) }

  /// A compaction's boundary, a turn's duration or a line that shows as a notice.
  private static func isNoticeLike(type: String?, subtype: String?) -> Bool {
    guard let kind = type == "system" ? subtype : type else { return false }
    return kind == "compact_boundary" || kind == "turn_duration" || Transcript.noticeTypes.contains(kind)
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    type = try container.decodeIfPresent(String.self, forKey: .type)
    subtype = try container.decodeIfPresent(String.self, forKey: .subtype)
    uuid = try container.decodeIfPresent(String.self, forKey: .uuid)
    parentUuid = try container.decodeIfPresent(String.self, forKey: .parentUuid)
    logicalParentUuid = try container.decodeIfPresent(String.self, forKey: .logicalParentUuid)
    timestamp = try container.decodeIfPresent(String.self, forKey: .timestamp)
    origin = try container.decodeIfPresent(JSONValue.self, forKey: .origin)
    hasTurnPosition = container.contains(.turnPosition)
    isMeta = try container.decodeIfPresent(Bool.self, forKey: .isMeta) ?? false
    isCompactSummary = try container.decodeIfPresent(Bool.self, forKey: .isCompactSummary) ?? false
    isSidechain = try container.decodeIfPresent(Bool.self, forKey: .isSidechain) ?? false
    attachment = type == "attachment" ? try container.decodeIfPresent(Queued.self, forKey: .attachment) : nil
    message = type == "user" || type == "assistant" || Self.isNoticeLike(type: type, subtype: subtype) ? try Message(from: decoder) : nil
  }

  /// Decodes a line, repairing lone surrogates. Nil for a line that is not JSON even after the repair, which the CLI skips too: one
  /// cut off while another process is still writing it, or the fragment a crash left behind.
  static func decode(_ data: Data) throws -> TranscriptLine? {
    do {
      return try JSONDecoder().decode(TranscriptLine.self, from: data)
    } catch {
      // Valid JSON that a known message type cannot decode is a real failure, unlike a torn line.
      guard !isJSON(data) else { throw error }
      guard let repaired = JSONValue.repairingLoneSurrogates(data), isJSON(repaired) else { return nil }

      return try JSONDecoder().decode(TranscriptLine.self, from: repaired)
    }
  }

  private static func isJSON(_ data: Data) -> Bool {
    do {
      _ = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
      return true
    } catch {
      return false
    }
  }
}

private extension Message {
  /// The ids of the tool calls and tool results the message carries.
  var toolIds: Set<String> {
    let blocks: [ContentBlock]

    switch kind {
    case .assistant(let assistant): blocks = assistant.message.content
    case .user(let user): blocks = user.content
    default: return []
    }

    return Set(blocks.compactMap { block in
      switch block {
      case .toolUse(let id, _, _): id
      case .toolResult(let id, _, _): id
      default: nil
      }
    })
  }
}
