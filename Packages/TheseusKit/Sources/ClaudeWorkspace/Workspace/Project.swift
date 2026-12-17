import ClaudeEngine
import Foundation

/// A working directory with Claude sessions. Sessions run in its `.claude/worktrees/` belong to it too.
@MainActor @Observable
public final class Project: Identifiable {
  public let path: URL
  /// In no particular order.
  public internal(set) var sessions: [Session] = []
  /// In the order they were made.
  public internal(set) var folders: [SessionFolder] = []

  public nonisolated var id: URL { path }
  public var name: String { path.lastPathComponent }
  /// Sessions no other session in this project started.
  public var rootSessions: [Session] { sessions.filter { $0.parent?.project !== self } }

  init(path: URL) {
    self.path = path
  }
}

/// A named group of a project's conversations, which only this app knows about.
public struct SessionFolder: Codable, Identifiable, Equatable, Sendable {
  public let id: String
  public var name: String
}
