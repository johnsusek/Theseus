import ClaudeEngine
import Foundation

/// A working directory with Claude sessions. Sessions run in its `.claude/worktrees/` belong to it too.
@MainActor @Observable
public final class Project: Identifiable {
  public let path: URL
  /// In no particular order.
  public internal(set) var sessions: [Session] = []

  public nonisolated var id: URL { path }
  public var name: String { path.lastPathComponent }
  /// Sessions no other session in this project started.
  public var rootSessions: [Session] { sessions.filter { $0.parent?.project !== self } }

  init(path: URL) {
    self.path = path
  }
}
