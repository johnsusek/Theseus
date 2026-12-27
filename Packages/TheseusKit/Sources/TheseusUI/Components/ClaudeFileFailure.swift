import ClaudeWorkspace
import Foundation
import TheseusCore

/// A change to one of the CLI's files that failed says why in its alert.
extension ClaudeJSONFile.Failure: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .locked(let file): String(localized: .Components.claudeFileLocked(file: displayPath(file.path)))
    case .notObject(let file): String(localized: .Components.claudeFileNotObject(file: displayPath(file.path)))
    case .mismatch(let file, let key): String(localized: .Components.claudeFileMismatch(key: key, file: displayPath(file.path)))
    }
  }
}
