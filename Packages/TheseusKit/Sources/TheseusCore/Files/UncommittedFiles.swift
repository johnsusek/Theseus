import ClaudeWorkspace
import Foundation

/// The files under a project that git has uncommitted changes to, staged, unstaged and untracked, asked for now and shortly after
/// every change in the repository, its `.git` included, so a commit counts. Empty outside a repository. The status takes no index lock,
/// whose file would set off another change.
@MainActor @Observable
public final class UncommittedFiles {
  /// The uncommitted files by absolute path.
  public private(set) var paths: [String: FileChange] = [:]
  @ObservationIgnored private var watch: Task<Void, Never>?

  /// Starts watching the repository that holds `root`, listing only the files under `root`.
  public init(root: URL) {
    watch = Task { [weak self] in
      var lines: [String] = []

      do {
        if let found = try await git(["rev-parse", "--show-toplevel", "--show-prefix"], in: root, limit: 1 << 16) { lines = found.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
      } catch is CancellationError {
        return
      } catch {
        log.error("git could not find the repository of \(root.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }

      guard !Task.isCancelled else { return }
      guard lines.count >= 2 else {
        self?.paths = [:]
        return
      }

      let top = URL(filePath: lines[0], directoryHint: .isDirectory)
      // What git ignores, such as a build's output, cannot change the status. A commit's objects come with changes to its refs and index.
      var ignored = [".git/objects/"]

      do {
        if let found = try await git(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"], in: top, limit: 1 << 22) { ignored += found.split(separator: "\0").map(String.init) }
      } catch is CancellationError {
        return
      } catch {
        log.error("git could not list what it ignores in \(root.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }

      let skipped = ignored

      for await _ in treeChanges(in: top, matching: top, filter: { path, _ in !skipped.contains { $0.hasSuffix("/") ? path.hasPrefix($0) || path == $0.dropLast() : path == $0 } }) {
        // A build or checkout writes in bursts, which this wait folds into one status.
        do {
          try await Task.sleep(for: .milliseconds(300))
        } catch {
          return
        }

        var paths: [String: FileChange] = [:]

        do {
          if let status = try await git(["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "."], in: root, limit: 1 << 22) { paths = uncommittedPaths(status, prefix: lines[1], root: root) }
        } catch is CancellationError {
          return
        } catch {
          log.error("git status failed in \(root.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        guard !Task.isCancelled, let self else { return }

        if paths != self.paths { self.paths = paths }
      }
    }
  }

  isolated deinit { watch?.cancel() }
}
