import Foundation

/// The folders added to a project, kept where the CLI keeps them: `permissions.additionalDirectories` in the project's
/// `.claude/settings.local.json`, so `claude` in a terminal reads the same list. The CLI skips that file in a folder that is not a git
/// repository and in a worktree, so every launch passes the folders with `--add-dir` as well.
public enum ProjectFolders {
  private static let key = ["permissions", "additionalDirectories"]

  /// The project's `.claude/settings.local.json`.
  public static func settings(of project: URL) -> URL { project.appending(path: ".claude/settings.local.json") }

  /// The added folders in the file's order, with `~` and paths relative to the project resolved. None when the file is missing, and
  /// logged and none when it cannot be read.
  public static func folders(of project: URL) -> [URL] { entries(of: project).map(\.url) }

  /// `--add-dir` for each added folder that exists.
  public static func launchArguments(for project: URL) -> [String] {
    folders(of: project).filter { FileManager.default.fileExists(atPath: $0.path) }.flatMap { ["--add-dir", $0.path] }
  }

  /// Adds `folder` to the project's `permissions.additionalDirectories`.
  public static func add(_ folder: URL, to project: URL) async throws {
    try await ClaudeJSONFile.update(settings(of: project), [.insert(folder.standardizedFileURL.path, into: key)])
  }

  /// Takes out every entry that names `folder`, however it is written.
  public static func remove(_ folder: URL, from project: URL) async throws {
    let path = folder.standardizedFileURL.path
    let edits = entries(of: project).filter { $0.url.path == path }.map { ClaudeJSONFile.Edit.remove($0.text, from: key) }
    guard !edits.isEmpty else { return }

    try await ClaudeJSONFile.update(settings(of: project), edits)
  }

  private static func entries(of project: URL) -> [(text: String, url: URL)] {
    let object: [String: Any]

    do {
      object = try ClaudeJSONFile.read(settings(of: project))
    } catch {
      log.error("Could not read \(settings(of: project).path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }

    let texts = (object["permissions"] as? [String: Any])?["additionalDirectories"] as? [String] ?? []
    return texts.map { text in
      let expanded = (text as NSString).expandingTildeInPath
      let url = expanded.hasPrefix("/") ? URL(filePath: expanded, directoryHint: .isDirectory) : project.appending(path: expanded, directoryHint: .isDirectory)
      return (text, url.standardizedFileURL)
    }
  }
}
