import Foundation

/// One run of a control. A control with no entry in `ProjectControls.runs` has not run since Theseus started.
struct ControlRun: Equatable {
  enum State: Equatable {
    case running(since: Date)
    case finished(exitCode: Int32, duration: Duration)
  }

  /// How long a run that ended well stays in the window's status and the Activity list.
  static let lingers: TimeInterval = 5

  let id = UUID()
  var state: State
  /// The last line of output with text in it, without terminal escapes, while it runs and after.
  var lastLine: String?
  /// Set once `stop` signaled it, so a toggle's exit code afterwards reads as stopped, not failed.
  var wasStopped = false
  /// When it ended, nil while it runs.
  var ended: Date?
  /// A failure nobody needs to hear about: the user saw it, or the agent ran the button and got the failure as its result.
  var isDismissed = false
  let log: URL
  var processId: pid_t?
  /// Where the output starts in `log`, past the header.
  let outputOffset: UInt64

  var isRunning: Bool { if case .running = state { true } else { false } }

  var failed: Bool {
    guard case .finished(let exitCode, _) = state else { return false }

    return exitCode != 0 && !wasStopped
  }

  /// A failure the user has not seen yet.
  var needsAttention: Bool { failed && !isDismissed }

  /// Whether the Activity list holds the run at `now`: while it runs, a failure until it is dismissed, and any other end for `lingers`.
  func isListed(at now: Date) -> Bool {
    if isRunning || needsAttention { return true }

    guard let ended, !failed, !wasStopped else { return false }

    return now.timeIntervalSince(ended) < Self.lingers
  }
}
