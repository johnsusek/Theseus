import Foundation

/// An error ClaudeWorkspace throws while reading a session's history.
public enum WorkspaceError: Error, Sendable, Equatable {
  /// A transcript line that did not decode as the message its type names.
  case historyLine(file: String, line: Int, reason: String)
}

extension WorkspaceError: LocalizedError {
  /// A sentence naming the file and line that failed and why.
  public var errorDescription: String? {
    switch self {
    case .historyLine(let file, let line, let reason): "Line \(line) of \(file) is unreadable: \(reason)"
    }
  }
}
