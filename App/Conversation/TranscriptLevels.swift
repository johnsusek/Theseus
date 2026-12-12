import Foundation
import Observation
import TheseusCore

/// Transcript levels picked for single conversations, by session id, over their project's level from View > Transcript.
@MainActor @Observable
final class TranscriptLevels {
  static let shared = TranscriptLevels()
  private static let key = "TranscriptLevelOverrides"
  private var levels = UserDefaults.standard.dictionary(forKey: TranscriptLevels.key) as? [String: Int] ?? [:] {
    didSet { UserDefaults.standard.set(levels, forKey: Self.key) }
  }

  func level(of session: String) -> TranscriptLevel? { levels[session].flatMap(TranscriptLevel.init) }

  /// Nil goes back to the project's level.
  func set(_ level: TranscriptLevel?, for session: String) { levels[session] = level?.rawValue }
}
