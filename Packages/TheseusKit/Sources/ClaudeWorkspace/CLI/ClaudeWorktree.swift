import ClaudeEngine
import Foundation

/// A git worktree that `claude --worktree` created under `<repo>/.claude/worktrees/`.
public struct ClaudeWorktree: Sendable, Hashable {
  public let path: URL
  /// The folder name under `.claude/worktrees/`.
  public let name: String
  /// The checked-out branch without `refs/heads/`, or nil for a detached HEAD.
  public let branch: String?
  /// The commit hash the worktree has checked out.
  public let head: String
  /// Claude locks a worktree with its session pid. The lock outlives the process.
  public let lockReason: String?

  /// True while the process named in the lock is still running.
  public var isInUse: Bool {
    guard let lockReason, let range = lockReason.range(of: #"pid (\d+)"#, options: .regularExpression), let pid = Int32(lockReason[range].dropFirst(4)) else { return false }
    return kill(pid, 0) == 0
  }

  /// The repository's worktrees that sit under a `.claude/worktrees/` folder, read from `git worktree list --porcelain`.
  public static func list(in repository: URL) async throws -> [ClaudeWorktree] {
    let output = try await runCommand(gitExecutable, ["worktree", "list", "--porcelain"], in: repository)

    return output.components(separatedBy: "\n\n").compactMap { record in
      var fields: [String: String] = [:]

      for line in record.split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1)
        fields[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
      }

      guard let path = fields["worktree"], let found = ClaudePaths.worktree(of: URL(filePath: path)) else { return nil }
      return ClaudeWorktree(path: URL(filePath: path), name: found.name, branch: fields["branch"]?.replacingOccurrences(of: "refs/heads/", with: ""), head: fields["HEAD"] ?? "", lockReason: fields["locked"])
    }
  }

  /// Thrown when a worktree has something to lose, so it stays at `path`.
  public struct Kept: Error {
    public let path: URL
  }

  /// Removes the worktree and its branch only when nothing would be lost: it sits under the repository's `.claude/worktrees/`, no live
  /// process holds its lock, it has no changed, untracked or ignored files, and its branch has no commit that another ref lacks.
  public func removeIfUntouched(from repository: URL) async throws {
    let expected = ClaudePaths.worktree(name, in: repository).resolvingSymlinksInPath().path
    guard path.resolvingSymlinksInPath().path == expected, !isInUse, let branch else { throw Kept(path: path) }

    // Commits on the branch that no other branch, tag or the main checkout's HEAD reaches.
    let unique = try await runCommand(gitExecutable, ["rev-list", "refs/heads/\(branch)", "--not", "--single-worktree", "--exclude=refs/heads/\(branch)", "--all"], in: repository)
    let status = try await runCommand(gitExecutable, ["status", "--porcelain", "--untracked-files=all", "--ignored", "--ignore-submodules=none"], in: path)
    guard status.isEmpty, unique.isEmpty else { throw Kept(path: path) }

    if lockReason != nil { _ = try await runCommand(gitExecutable, ["worktree", "unlock", path.path], in: repository) }

    // Keep Git's own cleanliness checks enabled at removal too.
    _ = try await runCommand(gitExecutable, ["worktree", "remove", path.path], in: repository)
    _ = try await runCommand(gitExecutable, ["branch", "-D", branch], in: repository)
  }
}
