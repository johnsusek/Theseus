/// When the user last clicked or typed in an applet, by window. Each interaction permits one request that acts for the user, made
/// within a second of it.
public struct AppletInputGate: Sendable {
  private var lastInput: [String: ContinuousClock.Instant] = [:]

  public init() {}

  public mutating func note(window: String, at time: ContinuousClock.Instant = .now) { lastInput[window] = time }

  /// Uses up the window's last interaction and returns whether it was recent enough.
  public mutating func take(window: String, at time: ContinuousClock.Instant = .now) -> Bool {
    guard let input = lastInput.removeValue(forKey: window) else { return false }

    return input.duration(to: time) <= .seconds(1)
  }

  public mutating func forget(window: String) { lastInput[window] = nil }
}
