import ClaudeEngine
import Foundation

/// What the session list needs from one `<session id>.jsonl`, or a subagent's `agent-<id>.jsonl`, read from its first message line and its tail.
struct TranscriptSummary: Sendable {
  let id: String
  let file: URL
  let workingDirectory: URL
  let gitBranch: String?
  let createdAt: Date?
  let updatedAt: Date
  let customTitle: String?
  let lastPrompt: String?
  let lastMessageAt: Date?
  /// The newest `wrap_up` recap in the tail, else the newest reply.
  let closing: String?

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
  }

  private static let chunkSize = 65_536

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
    var offset = try handle.seekToEnd()
    var length = UInt64(chunkSize)
    var partial = Data()
    let decoder = JSONDecoder()

    func readLines() throws -> [Data] {
      let count = min(offset, length)
      offset -= count
      try handle.seek(toOffset: offset)
      var chunk = try handle.read(upToCount: Int(count)) ?? Data()
      chunk.append(partial)
      let lines = chunk.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)

      if offset == 0 { return Array(lines.reversed()) }

      partial = lines.first ?? Data()
      return Array(lines.dropFirst().reversed())
    }

    let first = try readLines()
    let lines = first.compactMap { data -> (data: Data, line: TailLine)? in
      do {
        return (data: data, line: try decoder.decode(TailLine.self, from: data))
      } catch {
        return nil
      }
    }

    let visibleTypes: Set = ["user", "assistant", "attachment"]
    var lastMessageAt = lines.lazy.filter { visibleTypes.contains($0.line.type ?? "") && ($0.line.isSidechain != true || $0.line.type == "attachment") }.compactMap { date(of: $0.data) }.first

    // A subagent file contains sidechain messages. Its displayed transcript comes from the parent's Agent call.
    while !isAgent, lastMessageAt == nil, offset > 0 {
      length = min(length * 2, offset)
      lastMessageAt = try readLines().lazy.compactMap { date(of: $0) }.first
    }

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
      lastMessageAt: lastMessageAt,
      closing: closing(of: replies)
    )
  }

  private static func date(of data: Data) -> Date? {
    let raw: JSONValue

    do {
      raw = try JSONValue(parsing: data)
    } catch {
      return nil
    }

    guard isVisibleTranscriptMessage(raw), let timestamp = raw["timestamp"]?.string else { return nil }

    for format in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle()] {
      do {
        return try format.parse(timestamp)
      } catch {
        continue
      }
    }

    return nil
  }

  /// The newest `wrap_up` recap, Theseus's or the desktop app's, else the newest reply text. `contents` runs newest first.
  static func closing(of contents: some Sequence<[ContentBlock]>) -> String? {
    var reply: String?

    for content in contents {
      for block in content.reversed() {
        if case .toolUse(_, let name, let input) = block, name.hasSuffix("__wrap_up"), let recap = input["recap"]?.string, !recap.isEmpty { return recap }

        if reply == nil, case .text(let text) = block, !text.allSatisfy(\.isWhitespace) { reply = text }
      }
    }

    return reply
  }

  /// The title in `<session id>/custom-title.json`, which newer CLIs write next to the transcript.
  private static func sidecarTitle(of url: URL) -> String? {
    let file = url.deletingPathExtension().appending(path: "custom-title.json")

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
