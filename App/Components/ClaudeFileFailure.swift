import ClaudeWorkspace
import Foundation

/// A change to one of the CLI's files that failed says why in its alert.
extension ClaudeJSONFile.Failure: @retroactive LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .locked(let file): String(localized: .claudeFileLocked(file: (file.path as NSString).abbreviatingWithTildeInPath))
    case .notObject(let file): String(localized: .claudeFileNotObject(file: (file.path as NSString).abbreviatingWithTildeInPath))
    case .mismatch(let file, let key): String(localized: .claudeFileMismatch(key: key, file: (file.path as NSString).abbreviatingWithTildeInPath))
    }
  }
}
