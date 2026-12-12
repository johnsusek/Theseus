import Foundation

extension TriggerRun.Outcome {
  public var title: String {
    switch self {
    case .running: String(localized: .triggerOutcomeRunning)
    case .succeeded: String(localized: .triggerOutcomeSucceeded)
    case .skipped: String(localized: .triggerOutcomeSkipped)
    case .failed: String(localized: .triggerOutcomeFailed)
    case .blocked: String(localized: .triggerOutcomeBlocked)
    }
  }
}
