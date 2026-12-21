import ClaudeWorkspace
import Foundation

extension Session {
  /// How full the context gets before a row says so.
  public static let fullContext = 0.8

  /// How full the context is, from 0 to 1: what a process run here reported, else the newest reply's tokens over the window its
  /// model was last seen with. Nil when neither is known.
  public var contextFraction: Double? {
    if let usage = live?.contextUsage, usage.maxTokens > 0 { return Double(usage.totalTokens) / Double(usage.maxTokens) }

    guard let used = tail.contextTokens, let model = tail.model, let window = ContextWindows.tokens[model] else { return nil }

    return Double(used) / Double(window)
  }

  /// What the conversation left open, for the line under its row: a last turn that stopped early, background work still running,
  /// a wakeup it scheduled and a context that is nearly full. Empty for most conversations, and for a subagent.
  public func statusLine(now: Date = .now) -> String {
    guard agent == nil else { return "" }

    var facts: [String] = []
    let state = state
    let status = RowStatus(state)

    // A running turn says what it does, and a failed one here why it stopped, in the row's response line.
    if let stop = tail.stop, status == .finished || status == .closed { facts.append(String(localized: stop == .interrupted ? .statusStopped : .statusFailed)) }

    // Background work ends with its process, and a transcript read from disk can still list it as active.
    if state.isOpen {
      if let count = backgroundWork[.agent] { facts.append(String(localized: .sessionBackgroundAgents(count: count))) }

      if let count = backgroundWork[.bash] { facts.append(String(localized: .sessionBackgroundShells(count: count))) }

      if let count = backgroundWork[.monitor] { facts.append(String(localized: .sessionBackgroundMonitors(count: count))) }

      if let count = backgroundWork[.workflow] { facts.append(String(localized: .sessionBackgroundWorkflows(count: count))) }
    }

    if status == .finished, let wakeup = tail.wakeup, wakeup > now { facts.append(String(localized: .sessionWakesAt(time: wakeup.formatted(date: .omitted, time: .shortened)))) }

    if let fraction = contextFraction, fraction >= Self.fullContext { facts.append(String(localized: .sessionContextFull(percent: Int((min(fraction, 1) * 100).rounded())))) }

    return facts.joined(separator: " \u{B7} ")
  }
}
