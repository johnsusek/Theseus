import ClaudeWorkspace
import Foundation

/// A change to one of the CLI's files that failed says why in its alert.
extension ClaudeJSONFile.Failure: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .locked(let file): String(localized: .Components.claudeFileLocked(file: (file.path as NSString).abbreviatingWithTildeInPath))
    case .notObject(let file): String(localized: .Components.claudeFileNotObject(file: (file.path as NSString).abbreviatingWithTildeInPath))
    case .mismatch(let file, let key): String(localized: .Components.claudeFileMismatch(key: key, file: (file.path as NSString).abbreviatingWithTildeInPath))
    }
  }
}
