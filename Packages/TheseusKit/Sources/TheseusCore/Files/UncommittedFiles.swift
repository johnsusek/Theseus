import Foundation
import Subprocess

/// The files under a project that git has uncommitted changes to, staged, unstaged and untracked, asked for now and shortly after
/// every change in the repository, its `.git` included, so a commit counts. Empty outside a repository. The status takes no index lock,
/// whose file would set off another change.
@MainActor @Observable
public final class UncommittedFiles {
  public private(set) var paths: [String: FileChange] = [:]
  private let root: URL
  @ObservationIgnored private var watch: Task<Void, Never>?

  public init(root: URL) {
    self.root = root
    start()
  }

  public func start() {
    guard watch == nil else { return }

    watch = Task { [weak self, root] in
      guard !Task.isCancelled else { return }

      let git = ["-C", root.path]
      let found = try? await run(.path("/usr/bin/git"), arguments: Arguments(git + ["rev-parse", "--show-toplevel", "--show-prefix"]), output: .string(limit: 1 << 16), error: .discarded)
      let lines = (found?.standardOutput ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
      guard !Task.isCancelled else { return }
      guard found?.terminationStatus.isSuccess == true, lines.count >= 2 else {
        self?.paths = [:]
        return
      }

      for await _ in treeChanges(in: URL(filePath: lines[0], directoryHint: .isDirectory)) {
        // A build or checkout writes in bursts, which this wait folds into one status.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }

        let status = try? await run(.path("/usr/bin/git"), arguments: Arguments(git + ["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "."]), output: .string(limit: 1 << 22), error: .discarded)
        guard !Task.isCancelled, let self else { return }

        let paths = status?.terminationStatus.isSuccess == true ? uncommittedPaths(status?.standardOutput ?? "", prefix: lines[1], root: root) : [:]

        if paths != self.paths { self.paths = paths }
      }
    }
  }

  public func stop() {
    watch?.cancel()
    watch = nil
  }

  isolated deinit { watch?.cancel() }
}
