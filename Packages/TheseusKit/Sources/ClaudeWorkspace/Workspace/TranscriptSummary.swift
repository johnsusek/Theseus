import ClaudeEngine
import Foundation
import TheseusStorage

/// What the session list needs from one `<session id>.jsonl`, or a subagent's `agent-<id>.jsonl`, read from its first message line and its tail.
struct TranscriptSummary: Codable, Equatable, Sendable {
  let id: String
  let file: URL
  let workingDirectory: URL
  let gitBranch: String?
  let createdAt: Date?
  let updatedAt: Date
  let customTitle: String?
  let lastPrompt: String?
  /// The newest `wrap_up` recap in the tail, else the newest reply.
  let closing: String?
  /// The last turn's `wrap_up` question when it has reply buttons.
  let ask: NextStep?
  let tail: TurnTail

  private struct HeadLine: Decodable {
    let cwd: String?
    let gitBranch: String?
    let timestamp: String?
    let message: HeadMessage?
  }

  /// A prompt's text, nil for content blocks.
  private struct HeadMessage: Decodable {
    let content: String?

    private enum CodingKeys: String, CodingKey { case content }

    init(from decoder: any Decoder) throws {
      do {
        content = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .content)
      } catch {
        content = nil
      }
    }
  }

  private struct TailLine: Decodable {
    let type: String?
    let customTitle: String?
    let lastPrompt: String?
    let isSidechain: Bool?
    let turnPosition: JSONValue?
    let origin: JSONValue?
    let isApiErrorMessage: Bool?
    let toolUseResult: WakeupResult?
  }

  /// A ScheduleWakeup call's structured result. Any other tool's result reads as nil.
  private struct WakeupResult: Decodable {
    let scheduledFor: Double?

    private enum CodingKeys: String, CodingKey { case scheduledFor, clampedDelaySeconds }

    init(from decoder: any Decoder) throws {
      do {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scheduledFor = container.contains(.clampedDelaySeconds) ? try container.decode(Double.self, forKey: .scheduledFor) : nil
      } catch {
        scheduledFor = nil
      }
    }
  }

  /// A prompt or a line the CLI wrote in the user's name, when its content is blocks.
  private struct SpokenLine: Decodable {
    struct Body: Decodable {
      let content: [ContentBlock]
    }

    let message: Body
  }

  private struct ReplyLine: Decodable {
    struct Body: Decodable {
      struct Usage: Decodable {
        let input_tokens: Int?
        let cache_read_input_tokens: Int?
        let cache_creation_input_tokens: Int?
      }

      let model: String?
      let usage: Usage?
    }

    let message: Body
  }

  private static let chunkSize = 65_536
  /// How far back from the end a summary reads at most.
  private static let tailLimit: UInt64 = 4 << 20

  /// Nil for a transcript with no message yet, which has no working directory to file it under. A subagent's transcript is all
  /// sidechain lines, and its first line is its prompt.
  static func read(_ url: URL, isAgent: Bool = false) throws -> TranscriptSummary? {
    let handle = try FileHandle(forReadingFrom: url)
    defer {
      do {
        try handle.close()
      } catch {
        log.error("Transcript \(url.path, privacy: .public) not closed: \(error.localizedDescription, privacy: .public)")
      }
    }

    guard let head = try firstLine(in: handle, where: { $0.cwd != nil }), let cwd = head.cwd else { return nil }
    var reader = try ReverseFileLines(handle)
    let decoder = JSONDecoder()

    // A long last reply can fill a whole chunk, so chunks are read back until the tail holds the last turn's prompt and the
    // `last-prompt` line, or a subagent's last reply, up to `tailLimit`.
    let end = reader.offset
    var lines: [(data: Data, line: TailLine)] = []

    func isComplete() -> Bool {
      if isAgent { return lines.contains { $0.line.type == "assistant" } }

      let opensTurn = lines.contains { $0.line.type == "user" && $0.line.isSidechain != true && ($0.line.turnPosition != nil || $0.line.origin != nil) }
      return opensTurn && lines.contains { $0.line.type == "last-prompt" }
    }

    repeat {
      lines += try reader.nextChunk().compactMap { data -> (data: Data, line: TailLine)? in
        do {
          return (data: data, line: try decoder.decode(TailLine.self, from: data))
        } catch {
          return nil
        }
      }
    } while reader.offset > 0 && end - reader.offset < tailLimit && !isComplete()

    let tail = lines.map(\.line)
    // The closing comes from the last turn only, so a turn stopped before any reply does not show the previous turn's answer.
    // A prompt opens a turn as `TranscriptHistory` reads it: a line with `turnPosition`, or with `origin` where no line has one.
    let marksTurns = tail.contains { $0.turnPosition != nil }
    let lastTurn = isAgent ? lines[...] : lines.prefix { $0.line.type != "user" || $0.line.isSidechain == true || (marksTurns ? $0.line.turnPosition : $0.line.origin) == nil }
    let replies = lastTurn.lazy.filter { $0.line.type == "assistant" && ($0.line.isSidechain ?? false) == isAgent }.compactMap { entry -> [ContentBlock]? in
      do {
        return try decoder.decode(AssistantMessage.self, from: entry.data).message.content
      } catch {
        return nil
      }
    }
    let closing = closing(of: replies)
    var createdAt: Date?

    if let timestamp = head.timestamp {
      do {
        createdAt = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp)
      } catch {
        createdAt = nil
      }
    }

    return TranscriptSummary(
      id: url.deletingPathExtension().lastPathComponent,
      file: url,
      workingDirectory: URL(filePath: cwd, directoryHint: .isDirectory),
      gitBranch: head.gitBranch,
      createdAt: createdAt,
      updatedAt: try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast,
      // A long transcript can push its title line out of the tail; the CLI also keeps the title beside the transcript.
      customTitle: tail.first { $0.type == "custom-title" }?.customTitle ?? sidecarTitle(of: url),
      // A process that quit before its first reply wrote no `last-prompt` line, and only the first prompt names the session.
      lastPrompt: isAgent ? head.message?.content : tail.first { $0.type == "last-prompt" }?.lastPrompt ?? head.message?.content,
      closing: closing.text,
      ask: closing.ask,
      tail: isAgent ? TurnTail() : turnTail(lastTurn: lastTurn, tail: lines)
    )
  }

  /// What the last turn left behind. `lastTurn` and `tail` run newest first; the context is the newest reply's anywhere in the tail.
  private static func turnTail(lastTurn: ArraySlice<(data: Data, line: TailLine)>, tail: [(data: Data, line: TailLine)]) -> TurnTail {
    let decoder = JSONDecoder()
    var found = TurnTail()

    // An interruption or a failed request is the last thing its turn says.
    if let last = lastTurn.first(where: { $0.line.isSidechain != true && ($0.line.type == "assistant" || $0.line.type == "user") }) {
      if last.line.type == "assistant" {
        found.stop = last.line.isApiErrorMessage == true ? .failed : nil
      } else {
        do {
          let content = try decoder.decode(SpokenLine.self, from: last.data).message.content
          let wasInterrupted = content.contains { if case .text(let text) = $0 { EnglishMarkers.isInterruption(text) } else { false } }
          found.stop = wasInterrupted ? .interrupted : nil
        } catch {
          // A prompt typed as plain text is not the CLI's interruption line.
          found.stop = nil
        }
      }
    }

    let reply = tail.lazy.filter { $0.line.type == "assistant" && $0.line.isSidechain != true }.compactMap { entry -> ReplyLine.Body? in
      do {
        return try decoder.decode(ReplyLine.self, from: entry.data).message
      } catch {
        return nil
      }
    }.first { $0.model != "<synthetic>" && $0.usage != nil }

    if let reply, let usage = reply.usage {
      found.contextTokens = (usage.input_tokens ?? 0) + (usage.cache_read_input_tokens ?? 0) + (usage.cache_creation_input_tokens ?? 0)
      found.model = reply.model
    }

    let scheduled = lastTurn.first { $0.line.isSidechain != true && $0.line.toolUseResult?.scheduledFor != nil }
    found.wakeup = TurnTail.wakeup(scheduledFor: scheduled?.line.toolUseResult?.scheduledFor)
    return found
  }

  /// The newest `wrap_up` recap, Theseus's or the desktop app's, else the newest reply text, with that call's question when it has
  /// reply buttons. `contents` runs newest first.
  static func closing(of contents: some Sequence<[ContentBlock]>) -> (text: String?, ask: NextStep?) {
    var reply: String?

    for content in contents {
      for block in content.reversed() {
        if case .toolUse(_, let name, let input) = block, ToolKind(name: name, input: input) == .wrapUp, let recap = input["recap"]?.string, !recap.isEmpty {
          let step = NextStep(input: input)
          return (recap, step.isAnswerable ? step : nil)
        }

        if reply == nil, case .text(let text) = block, !text.allSatisfy(\.isWhitespace) { reply = text }
      }
    }

    return (reply, nil)
  }

  /// The title in `<session id>/custom-title.json`, which newer CLIs write next to the transcript.
  static func titleFile(for url: URL) -> URL { url.deletingPathExtension().appending(path: "custom-title.json") }

  private static func sidecarTitle(of url: URL) -> String? {
    let file = titleFile(for: url)

    do {
      return try JSONDecoder().decode(TailLine.self, from: Data(contentsOf: file)).customTitle
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      log.error("Title \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Reads whole lines from the start until one decodes and passes `match`. Lines can be megabytes, so chunks accumulate.
  private static func firstLine(in handle: FileHandle, where match: (HeadLine) -> Bool) throws -> HeadLine? {
    var buffer = Data()

    while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
      buffer.append(chunk)

      while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
        let line = buffer[buffer.startIndex..<newline]
        buffer.removeSubrange(buffer.startIndex...newline)

        do {
          let head = try JSONDecoder().decode(HeadLine.self, from: line)
          if match(head) { return head }
        } catch {
          continue
        }
      }
    }

    do {
      let head = try JSONDecoder().decode(HeadLine.self, from: buffer)
      return match(head) ? head : nil
    } catch {
      return nil
    }
  }
}
