import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// What the running turn is doing: waiting on a permission request, else retrying a failed request until a reply streams, else the CLI's own summary unless it quotes
/// the running command, else the running tool call, else the agents it waits for, else "Thinking". A session whose reply has ended stays busy while its background agents run.
public func activityLine(summary: String?, isWaiting: Bool, isStreaming: Bool = false, transcript: Transcript) -> String {
  if isWaiting { return String(localized: .activityWaitingForApproval) }

  if !isStreaming, let last = transcript.messages.last, case .system("api_retry") = last.kind, let attempt = last.fields?["attempt"]?.int, let limit = last.fields?["max_retries"]?.int {
    return String(localized: .activityRetrying(attempt: attempt, limit: limit))
  }

  let running = transcript.turns.last?.toolCallIds.reversed().lazy.compactMap { transcript.toolCall($0) }.first { $0.status == .running }

  // The CLI's summary sometimes quotes the running command verbatim; the call's own line reads better then.
  let quoted = String((running?.input["command"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))

  if let summary, !summary.isEmpty, quoted.count < 8 || !summary.contains(quoted) { return summary }

  if let running { return toolActivity(running.name, input: running.input) }

  let agents = transcript.tasks.count { $0.kind == .agent && $0.status.isActive }

  if agents > 0 { return agents == 1 ? String(localized: .activityWaitingForAgent) : String(localized: .activityWaitingForAgents(count: agents)) }

  return String(localized: .activityThinking)
}

/// "18.2k tokens", or the bare count under a thousand.
public func tokenCount(_ tokens: Int, locale: Locale) -> String {
  String(localized: .statusTokens(count: shortCount(tokens, locale: locale)))
}

/// "999", "54.8k", "200k", "1M": a count to at most one decimal.
public func shortCount(_ count: Int, locale: Locale) -> String {
  let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(locale)

  if count < 1000 { return "\(count)" }

  // From 999,950 the thousands round to 1,000, so the count reads in millions.
  if count < 999_950 { return (Double(count) / 1000).formatted(style) + "k" }

  return (Double(count) / 1_000_000).formatted(style) + "M"
}

/// How long an agent has run: "48s", "2m 04s", "1h 02m".
public func elapsedText(_ seconds: Int) -> String {
  let minutes = seconds / 60

  if minutes == 0 { return "\(seconds)s" }

  if minutes < 60 { return "\(minutes)m " + String(format: "%02ds", seconds % 60) }

  return "\(minutes / 60)h " + String(format: "%02dm", minutes % 60)
}
