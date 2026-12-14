import Foundation

/// The CLI's folder trust, kept as `projects[path].hasTrustDialogAccepted` in its global config. Print mode never asks, so a host
/// that runs the CLI that way asks itself. Like the CLI, a folder counts as trusted when it or a folder above it, up to its git root,
/// is, and trusting a folder inside a repository trusts the repository's root.
public enum WorkspaceTrust {
  /// `.claude.json` in `$CLAUDE_CONFIG_DIR`, or in the home folder.
  public static var configURL: URL {
    let folder = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) } ?? URL.homeDirectory
    return folder.appending(path: ".claude.json")
  }

  /// A config that is missing trusts nothing; one that exists and cannot be read throws.
  public static func isTrusted(_ folder: URL, config: URL = configURL) throws -> Bool {
    let projects = try read(config)["projects"] as? [String: Any] ?? [:]
    let root = gitRoot(of: folder)?.path
    var path = canonical(folder).path

    while true {
      if (projects[path] as? [String: Any])?["hasTrustDialogAccepted"] as? Bool == true { return true }

      let parent = (path as NSString).deletingLastPathComponent
      if path == root || parent == path { return false }

      path = parent
    }
  }

  /// Marks the folder's git root, or the folder itself outside a repository, as trusted, keeping everything else in the config.
  public static func trust(_ folder: URL, config: URL = configURL) throws {
    let key = (gitRoot(of: folder) ?? canonical(folder)).path
    var contents = try read(config)
    var projects = contents["projects"] as? [String: Any] ?? [:]
    var entry = projects[key] as? [String: Any] ?? [:]
    entry["hasTrustDialogAccepted"] = true
    projects[key] = entry
    contents["projects"] = projects

    let data = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .withoutEscapingSlashes])
    var permissions: Any?

    do {
      permissions = try FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions]
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Config \(config.path, privacy: .public) permissions not read: \(error.localizedDescription, privacy: .public)")
    }

    try data.write(to: config, options: .atomic)

    if let permissions { try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: config.path) }
  }

  private static func read(_ config: URL) throws -> [String: Any] {
    guard FileManager.default.fileExists(atPath: config.path) else { return [:] }

    return try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any] ?? [:]
  }

  private static func canonical(_ folder: URL) -> URL { folder.resolvingSymlinksInPath().standardizedFileURL }

  /// The nearest folder at or above `folder` holding `.git`, which is a folder in a repository and a file in a worktree.
  public static func gitRoot(of folder: URL) -> URL? {
    var path = canonical(folder).path

    // Walks paths, not URLs: a directory URL at the root has the parent `/../`, so comparing URLs never ends.
    while true {
      if FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) { return URL(filePath: path, directoryHint: .isDirectory) }

      let parent = (path as NSString).deletingLastPathComponent
      if parent == path { return nil }

      path = parent
    }
  }
}
