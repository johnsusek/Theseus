import Foundation
import Subprocess

/// The files under a project that git has uncommitted changes to, staged, unstaged and untracked, asked for now and shortly after
/// every change in the repository, its `.git` included, so a commit counts. Empty outside a repository. The status takes no index lock,
/// whose file would set off another change.
@MainActor @Observable
public final class UncommittedFiles {
  public private(set) var paths: [String: FileChange] = [:]
  @ObservationIgnored private var watch: Task<Void, Never>?

  public init(root: URL) {
    watch = Task { [weak self] in
      let git = ["-C", root.path]
      var lines: [String] = []

      do {
        let found = try await run(.path("/usr/bin/git"), arguments: Arguments(git + ["rev-parse", "--show-toplevel", "--show-prefix"]), output: .string(limit: 1 << 16), error: .discarded)
        if found.terminationStatus.isSuccess { lines = found.standardOutput.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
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

      for await _ in treeChanges(in: URL(filePath: lines[0], directoryHint: .isDirectory)) {
        // A build or checkout writes in bursts, which this wait folds into one status.
        do {
          try await Task.sleep(for: .milliseconds(300))
        } catch {
          return
        }

        var paths: [String: FileChange] = [:]

        do {
          let status = try await run(.path("/usr/bin/git"), arguments: Arguments(git + ["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "."]), output: .string(limit: 1 << 22), error: .discarded)
          if status.terminationStatus.isSuccess { paths = uncommittedPaths(status.standardOutput, prefix: lines[1], root: root) }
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
