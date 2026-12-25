import Foundation

/// A `HANDOFF.md` at the root of a project or one of its added folders, with the open tasks it lists.
public struct Handoff: Equatable, Sendable {
  public let file: URL
  public let modified: Date?
  /// In file order; a panel shows only the first `shownTasks`.
  public let tasks: [HandoffTask]

  public static let shownTasks = 5

  public init(file: URL, modified: Date?, tasks: [HandoffTask]) {
    self.file = file
    self.modified = modified
    self.tasks = tasks
  }

  /// The handoff at the root of each folder in `roots`, in their order. A missing root or file is an expected miss, a file that can't be
  /// read is logged, and a file of only whitespace counts as none.
  @concurrent
  public static func find(in roots: [URL]) async -> [Handoff] { roots.compactMap(read) }

  private static func read(root: URL) -> Handoff? {
    let names: [String]

    do {
      names = try FileManager.default.contentsOfDirectory(atPath: root.path)
    } catch {
      if (error as? CocoaError)?.code != .fileReadNoSuchFile { log.error("Could not list \(root.path, privacy: .public) for a handoff: \(error.localizedDescription, privacy: .public)") }

      return nil
    }

    guard let name = names.sorted().first(where: { $0.lowercased() == "handoff.md" }) else { return nil }

    let file = root.appending(path: name)
    let text: String
    let modified: Date?

    do {
      text = try String(contentsOf: file, encoding: .utf8)
      modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    } catch {
      log.error("Could not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }

    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

    return Handoff(file: file, modified: modified, tasks: tasks(in: text))
  }
}

/// One open item of a handoff.
public struct HandoffTask: Equatable, Sendable {
  /// The item's first paragraph as written, for the prompt.
  public let text: String
  /// The text without inline marks, for a button.
  public let title: String

  public init(text: String) {
    self.text = text
    title = Self.plain(text)
  }

  /// Code spans keep their text as written: each stands in as one mark-free character while emphasis comes out around it.
  private static func plain(_ text: String) -> String {
    var title = text
    var spans: [String] = []
    let marks = [
      (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),
      (#"!?\[([^\]]*)\]\[[^\]]*\]"#, "$1"),
      (#"\*+(?=\S)|(?<=\S)\*+"#, ""),
      (#"(?<!\w)_+(?=\S)|(?<=\S)_+(?!\w)"#, ""),
      (#"\s+"#, " ")
    ]

    for (pattern, template) in marks.prefix(2) { title = title.replacingOccurrences(of: pattern, with: template, options: .regularExpression) }

    title = title.components(separatedBy: "`").enumerated().map { index, part in
      guard !index.isMultiple(of: 2) else { return part }

      spans.append(part)
      return "\u{E000}"
    }.joined()

    for (pattern, template) in marks.dropFirst(2) { title = title.replacingOccurrences(of: pattern, with: template, options: .regularExpression) }

    let pieces = title.components(separatedBy: "\u{E000}")
    return (pieces[0] + zip(spans, pieces.dropFirst()).map { $0 + $1 }.joined()).trimmingCharacters(in: .whitespaces)
  }
}
