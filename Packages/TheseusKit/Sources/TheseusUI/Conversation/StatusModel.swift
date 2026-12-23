import AppKit
import ClaudeEngine
import ClaudeWorkspace
import StatsSnapshot
import TheseusCore
import Usage

/// One line of a meter popover: a title, a detail and a value on one line, and a bar under them when there is a fraction.
package struct MeterRow: Equatable {
  /// How close a limit is, which colors its bar and the plan usage gauge.
  package enum Level: Comparable {
    case normal, warning, critical

    init(severity: String) { self = severity == "critical" ? .critical : severity == "warning" ? .warning : .normal }

    package var color: NSColor {
      switch self {
      case .normal: .controlAccentColor
      case .warning: .systemOrange
      case .critical: .systemRed
      }
    }
  }

  package var title: String
  package var value: String
  package var fraction: Double?
  package var detail: String?
  package var level = Level.normal
  /// When the limit runs out before its reset at the rate used so far, under the bar.
  package var pace: String?
}

/// How full the context is, shown by the prompt's context gauge.
package struct ContextMeter: Equatable {
  package var used: Int
  package var max: Int

  package init(used: Int = 0, max: Int = 0) {
    self.used = used
    self.max = max
  }

  package var fraction: Double { max > 0 ? min(Double(used) / Double(max), 1) : 0 }

  /// Orange from half full, red from where the sidebar says the context is full.
  package var level: MeterRow.Level {
    switch fraction {
    case ..<0.5: .normal
    case ..<Session.fullContext: .warning
    default: .critical
    }
  }

  /// "Context: 54.8k of 200k tokens (27%)"
  package func tooltip(locale: Locale = .current) -> String {
    String(localized: .Components.statusContext(used: shortCount(used, locale: locale), max: shortCount(max, locale: locale), percent: Int((fraction * 100).rounded())))
  }

  /// The popover's rows: how full the context is, then what fills it.
  package func rows(_ categories: [ContextUsage.Category], locale: Locale = .current) -> [MeterRow] {
    let total = MeterRow(title: String(localized: .Components.contextTitle), value: String(localized: .Components.contextValue(used: shortCount(used, locale: locale), max: shortCount(max, locale: locale), percent: Int((fraction * 100).rounded()))), fraction: fraction, level: level)
    return [total] + categories.filter { $0.tokens > 0 }.map { MeterRow(title: $0.name, value: shortCount($0.tokens, locale: locale)) }
  }
}

/// The plan limits as the prompt's usage gauge and its popover show them. A limit scoped to one model, such as Weekly Fable, shows only
/// while the conversation on screen runs that model. Empty when the account has no limits or none were read yet.
package struct PlanMeter {
  package let plan: String?
  package let limits: [PlanUsage.Limit]
  /// Nil when credits are off.
  package let credits: PlanUsage.Credits?
  /// The purchased credits balance, which the usage reply leaves out; nil until read or when the read failed.
  package let balance: Double?

  /// Every limit, whatever model it is scoped to.
  package init(_ usage: PlanUsage?, plan: String? = nil, balance: Double?) {
    self.plan = plan
    limits = usage?.rateLimitsAvailable == true ? usage?.limits ?? [] : []
    credits = usage?.credits
    self.balance = balance
  }

  /// `model` is the resolved id the session runs, such as `claude-fable-5-2`.
  package init(_ usage: PlanUsage?, plan: String? = nil, balance: Double?, model: String?) {
    let all = PlanMeter(usage, plan: plan, balance: balance)
    self.plan = all.plan
    limits = all.limits.filter { limit in limit.scopeName.map { model?.lowercased().contains($0.lowercased()) == true } ?? true }
    credits = all.credits
    self.balance = balance
  }

  /// What credits can still pay: the balance, or less when the monthly cap is nearer. Nil without a balance.
  package var creditsLeft: Double? {
    guard let credits, let balance else { return nil }

    return min(balance, max((credits.cap ?? .infinity) - credits.spent, 0))
  }

  /// The share of this month's credits left, for the gauge's ring and the Credits row's bar: left against left plus spent.
  package var creditsFraction: Double {
    guard let credits, let left = creditsLeft, left + credits.spent > 0 else { return 0 }

    return left / (left + credits.spent)
  }

  /// Whether credits are paying for work: a limit is used up, credits are on and their cap is not reached.
  package var isOnCredits: Bool { isFull && credits.map { !$0.isCapReached } == true }

  /// The credits forecast from the usage history for the used-up limit that resets last, which is when credits stop paying. Nil
  /// unless credits are paying; reads the history file, so call it once per update.
  package func creditsBurn(now: Date = .now) -> CreditsBurn? {
    guard isOnCredits, let full = limits.filter({ $0.percent.rounded() >= 100 }).max(by: { ($0.resetsAt ?? "") < ($1.resetsAt ?? "") }) else { return nil }

    return StatsSnapshot.credits(history: UsageHistory.read(), limit: LimitID(kind: full.kind, scope: full.scopeName), now: now)
  }

  package var session: PlanUsage.Limit? { limits.first { $0.group == "session" } }
  package var weekly: PlanUsage.Limit? { limits.first { $0.group == "weekly" && $0.scopeName == nil } }

  /// The fullest weekly limit scoped to the model on screen, such as Weekly Fable.
  package var scoped: PlanUsage.Limit? { limits.filter { $0.group == "weekly" && $0.scopeName != nil }.max { $0.percent < $1.percent } }

  /// Whether a limit is used up, which turns the plan usage gauge into a red disc. Rounded as the popover rounds, so it agrees with a row reading 100%.
  package var isFull: Bool { limits.contains { $0.percent.rounded() >= 100 } }

  /// Whether a limit is past its warning threshold, where the CLI stops sending prompt suggestions.
  package var isNearLimit: Bool { limits.contains { $0.severity != "normal" } }

  package var header: String { plan.map { String(localized: .Components.planUsageHeaderPlan(plan: $0)) } ?? String(localized: .Components.planUsageHeader) }

  /// "5-hour limit 76%, Weekly all models 29%"
  package var summary: String? {
    guard !limits.isEmpty else { return nil }

    let parts = limits.map { String(localized: .Components.planUsageSummary(limit: Self.title($0), percent: Int($0.percent.rounded()))) }
    let left = isOnCredits ? creditsLeft.map { String(localized: .Components.planUsageCreditsSummary(credits: Int($0))) } : nil
    return ([left].compactMap { $0 } + parts).formatted(.list(type: .and, width: .narrow))
  }

  /// `burn` is the credits forecast from the usage history, which gives the Credits row its pace line.
  package func rows(now: Date = .now, burn: CreditsBurn? = nil) -> [MeterRow] {
    creditRows(burn: burn, now: now) + limits.map { limit in
      let resets = limit.resetsAt.flatMap { text -> Date? in
        do {
          return try Date(text, strategy: .iso8601)
        } catch {
          return nil
        }
      }
      let detail = resets.map { date in
        Calendar.current.isDate(date, inSameDayAs: now) ? String(localized: .Components.planUsageResetsAt(time: date.formatted(date: .omitted, time: .shortened))) : String(localized: .Components.planUsageResets(time: date.formatted(.dateTime.weekday(.abbreviated).hour().minute())))
      }
      // The 5-hour limit stops counting while credits pay, so its pace says nothing then.
      let pace = isOnCredits && limit.group == "session" ? nil : resets.flatMap { Self.projection(limit, resets: $0, now: now)?.runsOut == nil ? nil : Self.pace(limit, resets: $0, now: now) }
      return MeterRow(title: Self.title(limit), value: String(localized: .Components.planUsagePercent(percent: Int(limit.percent.rounded()))), fraction: limit.percent / 100, detail: detail, level: MeterRow.Level(severity: limit.severity), pace: pace)
    }
  }

  /// The Credits row while credits pay: credits left (or that the balance is unknown), a bar matching the gauge's ring, this month's
  /// spend against the cap and the forecast.
  private func creditRows(burn: CreditsBurn?, now: Date) -> [MeterRow] {
    guard isOnCredits, let credits, let cap = credits.cap else { return [] }

    let amount = { (value: Double) in value.formatted(.number.precision(.fractionLength(0...2))) }
    let pace = burn.map { burn in
      guard let runsOut = burn.runsOut else { return String(localized: .Components.planUsageCreditsPaceUnder(credits: Int(burn.atReset))) }

      let time = Calendar.current.isDate(runsOut, inSameDayAs: now) ? runsOut.formatted(date: .omitted, time: .shortened) : runsOut.formatted(.dateTime.weekday(.abbreviated).hour().minute())
      return String(localized: .Components.planUsagePaceOver(time: time))
    }
    let row = MeterRow(title: String(localized: .Components.planUsageCredits), value: creditsLeft.map { String(localized: .Components.planUsageCreditsLeft(credits: Int($0))) } ?? String(localized: .Components.planUsageBalanceUnknown), fraction: creditsFraction, detail: String(localized: .Components.planUsageCreditsUsed(spent: amount(credits.spent), cap: amount(cap))), level: MeterRow.Level(severity: credits.severity), pace: pace)
    return [row]
  }

  /// The projection as a line under the bar: when the limit runs out, else the percent it ends at.
  package static func pace(_ limit: PlanUsage.Limit, resets: Date, now: Date) -> String? {
    guard let projection = projection(limit, resets: resets, now: now) else { return nil }
    guard let full = projection.runsOut else { return String(localized: .Components.planUsagePaceUnder(percent: projection.percent)) }

    let time = Calendar.current.isDate(full, inSameDayAs: now) ? full.formatted(date: .omitted, time: .shortened) : full.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    return String(localized: .Components.planUsagePaceOver(time: time))
  }

  /// Projects the rate used since the window opened to its reset: when it runs out first, else the percent it ends at.
  /// Nil for a window other than 5 hours or a week, and in its first tenth, when the rate says little.
  package static func projection(_ limit: PlanUsage.Limit, resets: Date, now: Date) -> (runsOut: Date?, percent: Int)? {
    let length: TimeInterval? = limit.group == "session" ? 5 * 3600 : limit.group == "weekly" ? 7 * 86400 : nil
    guard let length, limit.percent > 0, limit.percent < 100 else { return nil }

    let elapsed = length - resets.timeIntervalSince(now)
    guard elapsed > length / 10 else { return nil }

    let full = now.addingTimeInterval(elapsed * (100 - limit.percent) / limit.percent)
    return (full < resets ? full : nil, Int((limit.percent * length / elapsed).rounded()))
  }

  private static func title(_ limit: PlanUsage.Limit) -> String {
    if limit.group == "session" { return String(localized: .Components.planUsageFiveHour) }

    if let model = limit.scopeName { return String(localized: .Components.planUsageWeeklyScoped(model: model)) }

    return limit.group == "weekly" ? String(localized: .Components.planUsageWeeklyAll) : limit.kind
  }
}
