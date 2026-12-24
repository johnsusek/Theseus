import Foundation
import StatsSnapshot

/// Finds the conversations of the last 7 days whose replies went above 200k tokens of context, reading only what each transcript
/// gained since the last scan. Subagent transcripts are left out, since their context is not the conversation's.
public struct LargeContextScanner: Sendable {
  private struct FileState: Sendable {
    var size: Int
    var modified: Date
    /// The file's number on its volume, which an atomic replacement changes.
    var identity: UInt64?
    var offset = 0
    /// The last bytes read, up to `offset`, which a file rewritten in place no longer has there.
    var tail = Data()
    /// Each large reply's date and context.
    var replies: [(date: Date, context: Int)] = []
    var label: Label?
  }

  /// A transcript's own title and the name of the project it files under.
  public typealias Label = (title: String?, project: String)

  private struct Row: Decodable {
    struct Message: Decodable {
      struct Usage: Decodable {
        let input_tokens: Int?
        let cache_read_input_tokens: Int?
        let cache_creation_input_tokens: Int?
      }

      let usage: Usage?
    }

    let type: String?
    let isSidechain: Bool?
    let timestamp: String?
    let message: Message?
  }

  /// The context, in tokens, a reply has to go above to count.
  public static let threshold = 200_000
  /// How far back a scan looks, in seconds.
  public static let span: TimeInterval = 7 * 86400

  private let projectsDirectory: URL
  /// Reads a transcript's label; nil for one with no message yet.
  private let label: @Sendable (URL) throws -> Label?
  private var files: [String: FileState] = [:]

  /// `projectsDirectory` is the CLI's folder of project transcript folders.
  public init(projectsDirectory: URL, label: @escaping @Sendable (URL) throws -> Label?) {
    self.projectsDirectory = projectsDirectory
    self.label = label
  }

  /// Newest first; `titles` are the names set in the app, which win over the transcript's own.
  public mutating func scan(titles: [String: String], now: Date = .now) -> [LargeContext] {
    let since = now.addingTimeInterval(-Self.span)
    let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .fileIdentifierKey]
    var seen: Set<String> = []
    var projects: [URL] = []
    let directory = projectsDirectory

    do {
      projects = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    } catch {
      log.error("Large contexts: cannot read \(directory.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    for project in projects {
      let transcripts: [URL]

      do {
        transcripts = try FileManager.default.contentsOfDirectory(at: project, includingPropertiesForKeys: keys).filter { $0.pathExtension == "jsonl" }
      } catch {
        continue
      }

      for file in transcripts {
        do {
          let values = try file.resourceValues(forKeys: Set(keys))
          guard let modified = values.contentModificationDate, let size = values.fileSize, modified >= since else { continue }

          seen.insert(file.path)
          var state = files[file.path] ?? FileState(size: 0, modified: .distantPast)

          if state.size == size && state.modified == modified && state.identity == values.fileIdentifier { continue }

          // A file that shrank or was replaced is read again from the start; `read` catches one rewritten in place.
          if size < state.offset || state.identity != values.fileIdentifier { state = FileState(size: 0, modified: .distantPast, identity: values.fileIdentifier) }

          try read(file, into: &state)
          state.replies.removeAll { $0.date < since }
          state.size = size
          state.modified = modified

          if !state.replies.isEmpty { state.label = try label(file) }

          files[file.path] = state
        } catch {
          log.error("Large contexts: \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
        }
      }
    }

    files = files.filter { seen.contains($0.key) }

    return files.compactMap { path, state in
      let recent = state.replies.filter { $0.date >= since }
      guard let label = state.label, let peak = recent.map(\.context).max(), let last = recent.map(\.date).max() else { return nil }

      let id = URL(filePath: path).deletingPathExtension().lastPathComponent
      let named = (titles[id] ?? label.title)?.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
      return LargeContext(id: id, title: named ?? "", project: label.project, peak: peak, lastReply: last)
    }
    .sorted { $0.lastReply > $1.lastReply }
  }

  /// Folds the whole lines added since `state.offset`; a line still being written waits for the next scan.
  private func read(_ file: URL, into state: inout FileState) throws {
    let handle = try FileHandle(forReadingFrom: file)
    defer {
      do {
        try handle.close()
      } catch {
        log.error("Large contexts: \(file.path, privacy: .public) not closed: \(error.localizedDescription, privacy: .public)")
      }
    }

    try handle.seek(toOffset: UInt64(state.offset - state.tail.count))

    if !state.tail.isEmpty, try handle.read(upToCount: state.tail.count) != state.tail {
      state = FileState(size: 0, modified: .distantPast, identity: state.identity)
      try handle.seek(toOffset: 0)
    }

    guard let data = try handle.readToEnd(), let end = data.lastIndex(of: 0x0A) else { return }

    let decoder = JSONDecoder()
    let marker = Data("\"usage\"".utf8)

    for line in data[..<end].split(separator: 0x0A) where line.range(of: marker) != nil {
      let row: Row

      do {
        row = try decoder.decode(Row.self, from: line)
      } catch {
        continue
      }

      guard row.type == "assistant", row.isSidechain != true, let usage = row.message?.usage, let text = row.timestamp, let date = Self.date(text) else { continue }

      let context = (usage.input_tokens ?? 0) + (usage.cache_read_input_tokens ?? 0) + (usage.cache_creation_input_tokens ?? 0)

      if context > Self.threshold { state.replies.append((date, context)) }
    }

    state.offset += end + 1 - data.startIndex
    state.tail = Data(data[...end].suffix(64))
  }

  private static func date(_ text: String) -> Date? {
    for format in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), .iso8601] {
      do {
        return try Date(text, strategy: format)
      } catch {
        continue
      }
    }

    return nil
  }
}
