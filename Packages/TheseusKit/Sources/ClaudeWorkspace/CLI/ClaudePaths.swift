import Foundation

/// Where the CLI keeps its files, and where `claude --worktree` puts a repository's worktrees.
public enum ClaudePaths {
  private static let configOverride = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) }

  /// The CLI's folder: `$CLAUDE_CONFIG_DIR`, or `~/.claude`.
  public static let configDirectory = configOverride ?? URL.homeDirectory.appending(path: ".claude")
  /// The CLI's global config: `.claude.json` in `$CLAUDE_CONFIG_DIR`, or in the home folder.
  public static let globalConfig = (configOverride ?? URL.homeDirectory).appending(path: ".claude.json")
  /// The Mac's managed folder, which holds `managed-settings.json`, its `managed-settings.d` drop-ins and the managed CLAUDE.md.
  public static let managedDirectory = URL(filePath: "/Library/Application Support/ClaudeCode", directoryHint: .isDirectory)

  /// The worktree `name` in `repository`: `<repository>/.claude/worktrees/<name>`.
  public static func worktree(_ name: String, in repository: URL) -> URL { repository.appending(path: ".claude/worktrees/\(name)") }

  /// Splits `<project>/.claude/worktrees/<name>[/...]` into the project and the worktree name.
  public static func worktree(of directory: URL) -> (project: URL, name: String)? {
    let components = directory.standardizedFileURL.pathComponents
    // The repository itself can sit below a `.claude` folder, such as `~/.claude` kept in git.
    guard let index = components.indices.dropLast(2).first(where: { components[$0] == ".claude" && components[$0 + 1] == "worktrees" }) else { return nil }

    return (URL(filePath: NSString.path(withComponents: Array(components[..<index])), directoryHint: .isDirectory), components[index + 2])
  }
}
