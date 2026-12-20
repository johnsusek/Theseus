import Foundation

/// The CLI's folder trust, kept as `projects[path].hasTrustDialogAccepted` in its global config. Print mode never asks, so a host
/// that runs the CLI that way asks itself. Like the CLI, a folder counts as trusted when it or a folder above it, up to its git root,
/// is, and trusting a folder inside a repository trusts the repository's root. A linked worktree shares its main repository's trust.
public enum WorkspaceTrust {
  struct LockTimeout: LocalizedError {
    let lock: URL
    var errorDescription: String? { "\(lock.path) is held by another process." }
  }

  /// `.claude.json` in `$CLAUDE_CONFIG_DIR`, or in the home folder.
  public static var configURL: URL {
    let folder = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) } ?? URL.homeDirectory
    return folder.appending(path: ".claude.json")
  }

  /// A config that is missing trusts nothing; one that exists and cannot be read throws.
  public static func isTrusted(_ folder: URL, config: URL = configURL) throws -> Bool {
    let projects = try read(config)["projects"] as? [String: Any] ?? [:]
    let isAccepted = { (path: String) in (projects[path] as? [String: Any])?["hasTrustDialogAccepted"] as? Bool == true }
    let root = gitRoot(of: folder)
    var path = canonical(folder).path

    while true {
      if isAccepted(path) { return true }

      let parent = (path as NSString).deletingLastPathComponent
      if path == root?.path || parent == path { break }

      path = parent
    }

    guard let main = root.flatMap(mainRepository) else { return false }

    return isAccepted(main.path)
  }

  /// Marks the folder's trust root (see `trustRoot`) as trusted, keeping everything else in the config. Holds the CLI's own config
  /// lock while it reads and writes, so a running CLI's change is not lost, and writes through a symlinked config to its target.
  public static func trust(_ folder: URL, config: URL = configURL) async throws {
    let key = trustRoot(of: folder).path
    let lock = URL(filePath: config.path + ".lock")
    try await acquire(lock)
    defer { release(lock) }

    var contents = try read(config)
    var projects = contents["projects"] as? [String: Any] ?? [:]
    var entry = projects[key] as? [String: Any] ?? [:]
    entry["hasTrustDialogAccepted"] = true
    projects[key] = entry
    contents["projects"] = projects

    let data = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .withoutEscapingSlashes])
    let target = config.resolvingSymlinksInPath()
    var permissions: Any?

    do {
      permissions = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Config \(target.path, privacy: .public) permissions not read: \(error.localizedDescription, privacy: .public)")
    }

    try data.write(to: target, options: .atomic)

    if let permissions { try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path) }
  }

  /// The folder whose entry `trust` sets: the main repository of a linked worktree, else the git root, else the folder itself.
  public static func trustRoot(of folder: URL) -> URL {
    guard let root = gitRoot(of: folder) else { return canonical(folder) }

    return mainRepository(of: root) ?? root
  }

  /// The CLI locks its config the way the `proper-lockfile` package does: `mkdir` of `<config>.lock`, stale after ten seconds.
  private static func acquire(_ lock: URL) async throws {
    for _ in 0..<50 {
      do {
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        return
      } catch CocoaError.fileWriteFileExists {
      }

      let modified = try FileManager.default.attributesOfItem(atPath: lock.path)[.modificationDate] as? Date

      if let modified, Date.now.timeIntervalSince(modified) > 10 {
        try FileManager.default.removeItem(at: lock)
        continue
      }

      try await Task.sleep(for: .milliseconds(100))
    }

    throw LockTimeout(lock: lock)
  }

  private static func release(_ lock: URL) {
    do {
      try FileManager.default.removeItem(at: lock)
    } catch {
      log.error("Config lock \(lock.path, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)")
    }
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

  /// The main repository of a linked worktree at `root`, read from its `.git` file's `gitdir: <main>/.git/worktrees/<name>` line.
  private static func mainRepository(of root: URL) -> URL? {
    let file = root.appending(path: ".git")
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue else { return nil }

    let text: String

    do {
      text = try String(contentsOf: file, encoding: .utf8)
    } catch {
      log.error("Worktree \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return nil
    }

    guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }

    let gitdir = URL(filePath: line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces), relativeTo: root).standardizedFileURL
    let parts = gitdir.pathComponents
    guard parts.count >= 3, parts[parts.count - 2] == "worktrees", parts[parts.count - 3] == ".git" else { return nil }

    return canonical(gitdir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
  }
}
