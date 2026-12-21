import Foundation

extension ClaudeConfig {
  /// A settings file the CLI reads: the user's, the Mac's managed one, or a project's shared or local one.
  public struct SettingsFile: Sendable, Equatable {
    /// User, managed, project for the shared `.claude/settings.json`, or local for `.claude/settings.local.json`.
    public let scope: Scope
    /// Nil for the user's and the managed file, which every project reads.
    public let project: URL?
    public let url: URL

    /// The file's top-level object; empty when it is missing, and logged and empty when it does not parse.
    var contents: [String: Any] { jsonObject(at: url) }
  }

  /// The user's file in `config`, the managed one in `managed`, then each project's shared and local file, whether or not they exist.
  public static func settingsFiles(config: URL, managed: URL, projects: [URL]) -> [SettingsFile] {
    var files = [SettingsFile(scope: .user, project: nil, url: config.appending(path: "settings.json")), SettingsFile(scope: .managed, project: nil, url: managed.appending(path: "managed-settings.json"))]

    for project in projects {
      files.append(SettingsFile(scope: .project, project: project, url: project.appending(path: ".claude/settings.json")))
      files.append(SettingsFile(scope: .local, project: project, url: project.appending(path: ".claude/settings.local.json")))
    }

    return files
  }
}
