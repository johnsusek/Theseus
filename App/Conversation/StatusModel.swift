import AppKit
import ClaudeEngine
import ClaudeWorkspace

/// One line of a meter popover: a title, a detail and a value on one line, and a bar under them when there is a fraction.
struct MeterRow: Equatable {
  /// How close a limit is, which colors its bar and the plan usage gauge.
  enum Level: Comparable {
    case normal, warning, critical

    init(severity: String) { self = severity == "critical" ? .critical : severity == "warning" ? .warning : .normal }

    var color: NSColor {
      switch self {
      case .normal: .controlAccentColor
      case .warning: .systemOrange
      case .critical: .systemRed
      }
    }
  }

  var title: String
  var value: String
  var fraction: Double?
  var detail: String?
  var level = Level.normal
}

/// How full the context is, shown by the prompt's context ring.
struct ContextMeter: Equatable {
  var used = 0
  var max = 0

  var fraction: Double { max > 0 ? min(Double(used) / Double(max), 1) : 0 }

  /// "Context: 54.8k of 200k tokens (27%)"
  func tooltip(locale: Locale = .current) -> String {
    String(localized: .statusContext(used: shortCount(used, locale: locale), max: shortCount(max, locale: locale), percent: Int((fraction * 100).rounded())))
  }

  /// The popover's rows: how full the context is, then what fills it.
  func rows(_ categories: [ContextUsage.Category], locale: Locale = .current) -> [MeterRow] {
    let total = MeterRow(title: String(localized: .contextTitle), value: String(localized: .contextValue(used: shortCount(used, locale: locale), max: shortCount(max, locale: locale), percent: Int((fraction * 100).rounded()))), fraction: fraction)
    return [total] + categories.filter { $0.tokens > 0 }.map { MeterRow(title: $0.name, value: shortCount($0.tokens, locale: locale)) }
  }
}

/// The plan limits as the prompt's usage gauge and its popover show them. A limit scoped to one model, such as Weekly Fable, shows only
/// while the conversation on screen runs that model. Empty when the account has no limits or none were read yet.
struct PlanMeter {
  let plan: String?
  let limits: [PlanUsage.Limit]

  /// Every limit, whatever model it is scoped to.
  init(_ usage: PlanUsage?) {
    plan = usage?.subscriptionType?.capitalized
    limits = usage?.rateLimitsAvailable == true ? usage?.limits ?? [] : []
  }

  /// `model` is the resolved id the session runs, such as `claude-fable-5-2`.
  init(_ usage: PlanUsage?, model: String?) {
    let all = PlanMeter(usage)
    plan = all.plan
    limits = all.limits.filter { limit in limit.scopeName.map { model?.lowercased().contains($0.lowercased()) == true } ?? true }
  }

  var session: PlanUsage.Limit? { limits.first { $0.group == "session" } }
  var weekly: PlanUsage.Limit? { limits.first { $0.group == "weekly" && $0.scopeName == nil } }

  /// The fullest weekly limit scoped to the model on screen, such as Weekly Fable.
  var scoped: PlanUsage.Limit? { limits.filter { $0.group == "weekly" && $0.scopeName != nil }.max { $0.percent < $1.percent } }

  /// Whether a limit is used up, which turns the plan usage gauge into a red disc. Rounded as the popover rounds, so it agrees with a row reading 100%.
  var isFull: Bool { limits.contains { $0.percent.rounded() >= 100 } }

  var header: String { plan.map { String(localized: .planUsageHeaderPlan(plan: $0)) } ?? String(localized: .planUsageHeader) }

  /// "5-hour limit 76%, Weekly all models 29%"
  var summary: String? {
    limits.isEmpty ? nil : limits.map { String(localized: .planUsageSummary(limit: Self.title($0), percent: Int($0.percent.rounded()))) }.formatted(.list(type: .and, width: .narrow))
  }

  func rows(now: Date = .now) -> [MeterRow] {
    limits.map { limit in
      let resets = limit.resetsAt.flatMap { try? Date($0, strategy: .iso8601) }
      let detail = resets.map { date in
        Calendar.current.isDate(date, inSameDayAs: now) ? String(localized: .planUsageResetsAt(time: date.formatted(date: .omitted, time: .shortened))) : String(localized: .planUsageResets(time: date.formatted(.dateTime.weekday(.abbreviated).hour().minute())))
      }
      return MeterRow(title: Self.title(limit), value: String(localized: .planUsagePercent(percent: Int(limit.percent.rounded()))), fraction: limit.percent / 100, detail: detail, level: MeterRow.Level(severity: limit.severity))
    }
  }

  /// Where the limits are headed at the rate used so far: the first to run out before its reset, else the one that ends fullest.
  func pace(now: Date = .now) -> String? {
    let projected = limits.compactMap { limit in
      limit.resetsAt.flatMap { try? Date($0, strategy: .iso8601) }.flatMap { Self.projection(limit, resets: $0, now: now) }.map { (limit: limit, projection: $0) }
    }

    if let first = projected.compactMap({ item in item.projection.runsOut.map { (limit: item.limit, full: $0) } }).min(by: { $0.full < $1.full }) {
      let time = Calendar.current.isDate(first.full, inSameDayAs: now) ? first.full.formatted(date: .omitted, time: .shortened) : first.full.formatted(.dateTime.weekday(.abbreviated).hour().minute())
      return String(localized: .planUsagePaceOver(limit: Self.title(first.limit), time: time))
    }

    guard let fullest = projected.max(by: { $0.projection.percent < $1.projection.percent }) else { return nil }

    return String(localized: .planUsagePaceUnder(limit: Self.title(fullest.limit), percent: fullest.projection.percent))
  }

  /// Projects the rate used since the window opened to its reset: when it runs out first, else the percent it ends at.
  /// Nil for a window other than 5 hours or a week, and in its first tenth, when the rate says little.
  static func projection(_ limit: PlanUsage.Limit, resets: Date, now: Date) -> (runsOut: Date?, percent: Int)? {
    let length: TimeInterval? = limit.group == "session" ? 5 * 3600 : limit.group == "weekly" ? 7 * 86400 : nil
    guard let length, limit.percent > 0, limit.percent < 100 else { return nil }

    let elapsed = length - resets.timeIntervalSince(now)
    guard elapsed > length / 10 else { return nil }

    let full = now.addingTimeInterval(elapsed * (100 - limit.percent) / limit.percent)
    return (full < resets ? full : nil, Int((limit.percent * length / elapsed).rounded()))
  }

  private static func title(_ limit: PlanUsage.Limit) -> String {
    if limit.group == "session" { return String(localized: .planUsageFiveHour) }

    if let model = limit.scopeName { return String(localized: .planUsageWeeklyScoped(model: model)) }

    return limit.group == "weekly" ? String(localized: .planUsageWeeklyAll) : limit.kind
  }
}

/// What the running turn is doing: waiting on a permission request, else retrying a failed request until a reply streams, else the CLI's own summary unless it quotes
/// the running command, else the running tool call, else the agents it waits for, else "Thinking". A session whose reply has ended stays busy while its background agents run.
func activityLine(summary: String?, isWaiting: Bool, isStreaming: Bool = false, transcript: Transcript) -> String {
  if isWaiting { return String(localized: .activityWaitingForApproval) }

  if !isStreaming, let last = transcript.messages.last, last.raw["subtype"]?.string == "api_retry", let attempt = last.raw["attempt"]?.int, let limit = last.raw["max_retries"]?.int {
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

/// The name a model goes by in the row. The CLI's default entry is "Default (recommended)", so it takes the name of the model it resolves to.
func modelName(_ model: InitializeInfo.Model?, id: String?, among models: [InitializeInfo.Model]) -> String {
  guard let model else { return id ?? String(localized: .modelUnknown) }

  guard model.value == "default" else { return model.displayName }

  return models.first { $0.value != "default" && $0.resolvedModel == model.resolvedModel }?.displayName ?? model.displayName
}

func effortName(_ level: String) -> String {
  level == "xhigh" ? String(localized: .effortExtraHigh) : level.capitalized
}

func modeName(_ mode: PermissionMode) -> String {
  switch mode {
  case .default: String(localized: .modeAsk)
  case .acceptEdits: String(localized: .modeAcceptEdits)
  case .plan: String(localized: .modePlan)
  case .auto: String(localized: .modeAuto)
  case .bypassPermissions: String(localized: .modeBypassPermissions)
  case .dontAsk: String(localized: .modeDontAsk)
  default: mode.rawValue
  }
}

/// "18.2k tokens", or the bare count under a thousand.
func tokenCount(_ tokens: Int, locale: Locale) -> String {
  String(localized: .statusTokens(count: shortCount(tokens, locale: locale)))
}

/// "999", "54.8k", "200k", "1M": a count to at most one decimal.
func shortCount(_ count: Int, locale: Locale) -> String {
  let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(locale)

  if count < 1000 { return "\(count)" }

  if count < 1_000_000 { return (Double(count) / 1000).formatted(style) + "k" }

  return (Double(count) / 1_000_000).formatted(style) + "M"
}

/// How long an agent has run: "48s", "2m 04s", "1h 02m".
func elapsedText(_ seconds: Int) -> String {
  let minutes = seconds / 60

  if minutes == 0 { return "\(seconds)s" }

  if minutes < 60 { return "\(minutes)m " + String(format: "%02ds", seconds % 60) }

  return "\(minutes / 60)h " + String(format: "%02dm", minutes % 60)
}
