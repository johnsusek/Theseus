import Foundation

extension ClaudeConfig {
  /// A settings file the CLI reads: the user's, one of the Mac's managed ones, or a project's shared or local one.
  public struct SettingsFile: Sendable, Equatable {
    /// User, managed, project for the shared `.claude/settings.json`, or local for `.claude/settings.local.json`.
    public let scope: Scope
    /// Nil for the user's and the managed files, which every project reads.
    public let project: URL?
    /// The file's location, which may not exist.
    public let url: URL

    /// The file's top-level object; empty when it is missing, and logged and empty when it does not parse.
    var contents: [String: Any] { jsonObject(at: url) }
  }

  /// The user's file in `config`, the managed ones in `managed`, then each project's shared and local file. Every file but a managed
  /// drop-in lists whether or not it exists.
  public static func settingsFiles(config: URL, managed: URL, projects: [URL]) -> [SettingsFile] {
    var files = [SettingsFile(scope: .user, project: nil, url: config.appending(path: "settings.json"))]
    files += managedFiles(in: managed).map { SettingsFile(scope: .managed, project: nil, url: $0) }

    for project in projects {
      files.append(SettingsFile(scope: .project, project: project, url: project.appending(path: ".claude/settings.json")))
      files.append(SettingsFile(scope: .local, project: project, url: project.appending(path: ".claude/settings.local.json")))
    }

    return files
  }

  /// `managed-settings.json`, then the visible `*.json` files in `managed-settings.d` in alphabetical order, the order the CLI merges
  /// them in: a later file's single value replaces an earlier one's, lists combine and objects merge key by key.
  static func managedFiles(in managed: URL) -> [URL] {
    let folder = managed.appending(path: "managed-settings.d", directoryHint: .isDirectory)
    let names: [String]

    do {
      names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    } catch CocoaError.fileReadNoSuchFile {
      names = []
    } catch {
      log.error("Could not list \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      names = []
    }

    let dropIns = names.filter { !$0.hasPrefix(".") && $0.hasSuffix(".json") }.sorted().map { folder.appending(path: $0) }
    return [managed.appending(path: "managed-settings.json")] + dropIns
  }
}
