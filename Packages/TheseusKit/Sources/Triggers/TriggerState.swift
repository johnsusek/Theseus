import Foundation

/// Where a trigger file stands: one that does not read, or one that reads held against the registry.
public enum TriggerState: Equatable, Sendable {
  /// `paused` is the trigger's own pause; `pausedAll` is an active trigger held by Pause All.
  case unapproved, edited, approved, paused, pausedAll
  /// The file does not read, for this reason.
  case problem(TriggerFile.Problem)

  /// What a list says beside the trigger's name, nil for one that is approved and runs.
  public var label: String? {
    switch self {
    case .approved: nil
    case .unapproved: String(localized: .triggerStateUnapproved)
    case .edited: String(localized: .triggerStateEdited)
    case .paused: String(localized: .triggerStatePaused)
    case .pausedAll: String(localized: .triggerStatePausedAll)
    case .problem(let problem): problem.localizedDescription
    }
  }
}

extension TriggerRegistry {
  /// Where the trigger file at `path` stands, whose text and gate files hash to `hash`.
  public func state(of path: String, hash: String) -> TriggerState {
    guard let entry = triggers[path] else { return .unapproved }
    guard entry.hash == hash else { return .edited }

    if entry.paused { return .paused }

    return pausedAll ? .pausedAll : .approved
  }
}
