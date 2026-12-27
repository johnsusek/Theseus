import ClaudeEngine
import Foundation

/// A file a tool call saved, as its input names it.
public struct WrittenFile: Equatable, Sendable {
  public let path: String
  /// Whether the call wrote the file's whole text; false for an edit, which keeps the rest of what was there.
  public let isWhole: Bool

  /// The file, with a relative path taken from `directory`, the session's. Nil for a relative path in a worktree: the txt server takes
  /// it from the folder it started in, which can be the project's own checkout, so the file here may not be the one Claude saved.
  func url(in directory: URL) -> URL? {
    guard path.hasPrefix("/") || ClaudePaths.worktree(of: directory) == nil else { return nil }

    return URL(filePath: path, relativeTo: directory).absoluteURL
  }

  /// The files a successful call to the tool `name` with `input` saved: one for Write and the edit tools, any number for txt.
  /// Files that txt changed through a find (`@@ %`) are not named in its input, so they are left out.
  static func all(name: String, input: JSONValue) -> [WrittenFile] {
    if name == ToolName.txt { return txt(input["spec"]?.string ?? "") }

    switch ToolKind(name: name, input: input) {
    case .file(.write), .file(.edit):
      guard let path = (input["file_path"] ?? input["notebook_path"])?.string else { return [] }

      return [WrittenFile(path: path, isWhole: name == ToolName.write)]
    default:
      return []
    }
  }

  /// A header line is `@@ write PATH`, or `@@ PATH` and where the edit goes: `swap`, `0+`, `$+`, `*~` or line numbers. A header with
  /// no path edits the file of the header before.
  private static func txt(_ spec: String) -> [WrittenFile] {
    spec.split(whereSeparator: \.isNewline).compactMap { line in
      if let write = line.wholeMatch(of: /@@ write (.+)/) { return WrittenFile(path: String(write.1), isWhole: true) }
      guard line.prefixMatch(of: #/@@ (?:read|find/?|%) /#) == nil else { return nil }

      return line.wholeMatch(of: #/@@ (.+?) (?:swap|\$\+|\*~/?|\d+(?:-\d*)?[+~]?/?(?: .*)?)/#).map { WrittenFile(path: String($0.1), isWhole: false) }
    }
  }
}
