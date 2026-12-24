import Foundation
import TheseusCore

package extension TranscriptLens {
  /// The lens's name in the toolbar and the View menu.
  var title: String {
    switch self {
    case .transcript: String(localized: .lensTranscript)
    case .diffs: String(localized: .lensDiffs)
    case .images: String(localized: .lensImages)
    case .commands: String(localized: .lensCommands)
    case .files: String(localized: .lensFiles)
    }
  }

  /// The lens's SF Symbol in the toolbar.
  var symbolName: String {
    switch self {
    case .transcript: "text.bubble"
    case .diffs: "plusminus"
    case .images: "photo.on.rectangle"
    case .commands: "apple.terminal"
    case .files: "doc"
    }
  }

  /// What the lens says while the conversation has nothing for it; the whole transcript says nothing.
  var emptyNote: String? {
    switch self {
    case .transcript: nil
    case .diffs: String(localized: .lensEmptyDiffs)
    case .images: String(localized: .lensEmptyImages)
    case .commands: String(localized: .lensEmptyCommands)
    case .files: String(localized: .lensEmptyFiles)
    }
  }
}
