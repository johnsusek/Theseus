import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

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
  /// Where the limit is headed at the rate used so far, as a dot on the bar.
  package var projected: Double?
  /// When the limit runs out before its reset at the rate used so far, under the bar.
  package var pace: String?
}

/// How full the context is, shown by the prompt's context ring.
package struct ContextMeter: Equatable {
  package var used: Int
  package var max: Int

  package init(used: Int = 0, max: Int = 0) {
    self.used = used
    self.max = max
  }

  package var fraction: Double { max > 0 ? min(Double(used) / Double(max), 1) : 0 }

  /// "Context: 54.8k of 200k tokens (27%)"
  package func tooltip(locale: Locale = .current) -> String {
    String(localized: .Components.statusContext(used: shortCount(used, locale: locale), max: shortCount(max, locale: locale), percent: Int((fraction * 100).rounded())))
  }

  /// The popover's rows: how full the context is, then what fills it.
  package func rows(_ categories: [ContextUsage.Category], locale: Locale = .current) -> [MeterRow] {
    let total = MeterRow(title: String(localized: .Components.contextTitle), value: String(localized: .Components.contextValue(used: shortCount(used, locale: locale), max: shortCount(max, locale: locale), percent: Int((fraction * 100).rounded()))), fraction: fraction)
    return [total] + categories.filter { $0.tokens > 0 }.map { MeterRow(title: $0.name, value: shortCount($0.tokens, locale: locale)) }
  }
}

/// The plan limits as the prompt's usage gauge and its popover show them. A limit scoped to one model, such as Weekly Fable, shows only
/// while the conversation on screen runs that model. Empty when the account has no limits or none were read yet.
package struct PlanMeter {
  package let plan: String?
  package let limits: [PlanUsage.Limit]

  /// Every limit, whatever model it is scoped to.
  package init(_ usage: PlanUsage?) {
    plan = usage?.subscriptionType?.capitalized
    limits = usage?.rateLimitsAvailable == true ? usage?.limits ?? [] : []
  }

  /// `model` is the resolved id the session runs, such as `claude-fable-5-2`.
  package init(_ usage: PlanUsage?, model: String?) {
    let all = PlanMeter(usage)
    plan = all.plan
    limits = all.limits.filter { limit in limit.scopeName.map { model?.lowercased().contains($0.lowercased()) == true } ?? true }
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
    limits.isEmpty ? nil : limits.map { String(localized: .Components.planUsageSummary(limit: Self.title($0), percent: Int($0.percent.rounded()))) }.formatted(.list(type: .and, width: .narrow))
  }

  package func rows(now: Date = .now) -> [MeterRow] {
    limits.map { limit in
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
      let projection = resets.flatMap { Self.projection(limit, resets: $0, now: now) }
      let pace = projection?.runsOut == nil ? nil : resets.flatMap { Self.pace(limit, resets: $0, now: now) }
      return MeterRow(title: Self.title(limit), value: String(localized: .Components.planUsagePercent(percent: Int(limit.percent.rounded()))), fraction: limit.percent / 100, detail: detail, level: MeterRow.Level(severity: limit.severity), projected: projection.map { Double($0.percent) / 100 }, pace: pace)
    }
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
