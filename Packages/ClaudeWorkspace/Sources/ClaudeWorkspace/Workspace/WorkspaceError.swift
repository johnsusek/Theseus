import Foundation

public enum WorkspaceError: Error, Sendable, Equatable {
  /// A transcript line that did not decode as the message its type names.
  case historyLine(file: String, line: Int, reason: String)
  /// A move would put an item where `folder` already has one by that name.
  case nameTaken(name: String, folder: URL)
}

extension WorkspaceError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .historyLine(let file, let line, let reason): "Line \(line) of \(file) is unreadable: \(reason)"
    case .nameTaken(let name, let folder): "\(folder.path) already has an item named \(name)."
    }
  }
}
