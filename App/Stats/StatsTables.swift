import ClaudeEngine
import ClaudeWorkspace
import Foundation
import TheseusUI

/// One table on the Stats page, already formatted, so the view and Copy read the same text.
struct StatsTable: Identifiable {
  var id: String
  var title: String
  var columns: [String]
  var lines: [StatsLine]
  var hasHistory = false
}

struct StatsLine: Identifiable {
  var id: String
  var name: String
  var help: String?
  var cells: [String]
  /// Daily values for the sparkline, nil for a line with none.
  var history: [Double?]?
  /// A fraction of the table's largest value, drawn as a bar.
  var bar: Double?
  /// The conversation a double-click opens.
  var session: String?

  var copyText: String { ([name] + cells).joined(separator: "\t") }
}

enum StatsTables {
  /// An Activity page's tables.
  static func activity(_ page: StatsPage, report: StatsReport, period: StatsPeriod) -> [StatsTable] {
    let kinds: [StatsBreakdown.Kind] = switch page {
    case .projects: [.projects, .apps]
    case .models: [.models, .efforts]
    case .tools: [.tools, .mcpServers, .skills, .agentTypes, .askedCommands]
    case .hours: [.hours]
    default: []
    }

    guard page != .summary else { return Stat.Group.allCases.map { stats(report, group: $0) } }

    return (report.breakdowns[period] ?? []).filter { kinds.contains($0.kind) && !$0.rows.isEmpty }.map(breakdown)
  }

  static func pace(_ usage: PlanUsage?, now: Date) -> StatsTable {
    let meter = PlanMeter(usage)
    let columns = [String(localized: .statsPaceUsed), String(localized: .statsPaceResets), String(localized: .statsPaceElapsed), String(localized: .statsPaceProjection)]
    var lines = zip(meter.limits, meter.rows(now: now)).enumerated().map { index, pair in
      let (limit, row) = pair
      let resets = limit.resetsAt.flatMap { text -> Date? in
        do { return try Date(text, strategy: .iso8601) } catch { return nil }
      }
      let length: TimeInterval? = limit.group == "session" ? 5 * 3600 : limit.group == "weekly" ? 7 * 86400 : nil
      let elapsed = resets.flatMap { date in length.map { min(max(($0 - date.timeIntervalSince(now)) / $0, 0), 1) } }
      let cells = [row.value, resets?.formatted(.dateTime.weekday(.abbreviated).hour().minute()) ?? "", elapsed?.formatted(.percent.precision(.fractionLength(0))) ?? "", resets.flatMap { PlanMeter.pace(limit, resets: $0, now: now) } ?? ""]
      return StatsLine(id: "pace.\(index)", name: row.title, cells: cells)
    }

    if lines.isEmpty { lines = [StatsLine(id: "pace.empty", name: String(localized: .statsPaceEmpty), cells: [])] }

    return StatsTable(id: "pace", title: String(localized: .statsGroupPace), columns: columns, lines: lines)
  }

  static func stats(_ report: StatsReport, group: Stat.Group) -> StatsTable {
    let columns = [String(localized: .statsPeriodToday), String(localized: .statsPeriodWeek), String(localized: .statsPeriodMonth), String(localized: .statsColumnHistory)]
    let lines = report.rows.filter { $0.stat.group == group }.map { row in
      StatsLine(id: "stat.\(row.stat.rawValue)", name: String(localized: label(row.stat)), cells: StatsPeriod.allCases.map { format(row.values[$0], row.stat.format) }, history: row.daily.isEmpty ? nil : row.daily)
    }
    return StatsTable(id: "group.\(group)", title: String(localized: title(group)), columns: columns, lines: lines, hasHistory: true)
  }

  static func breakdown(_ breakdown: StatsBreakdown) -> StatsTable {
    let largest = breakdown.rows.compactMap { $0.values.first ?? nil }.max() ?? 0
    let lines = breakdown.rows.enumerated().map { index, row in
      StatsLine(
        id: "\(breakdown.kind.rawValue).\(index)",
        name: name(row.name, kind: breakdown.kind),
        help: row.detail,
        cells: zip(row.values, breakdown.kind.formats).map { format($0, $1) },
        bar: breakdown.kind == .hours && largest > 0 ? (row.values.first.flatMap(\.self) ?? 0) / largest : nil
      )
    }
    return StatsTable(id: breakdown.kind.rawValue, title: String(localized: title(breakdown.kind)), columns: columns(breakdown.kind).map { String(localized: $0) }, lines: lines)
  }

  private static func name(_ name: String, kind: StatsBreakdown.Kind) -> String {
    if kind == .hours, let hour = Int(name), let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now) { return date.formatted(.dateTime.hour()) }

    if name.isEmpty { return String(localized: .statsUnknown) }

    return kind == .efforts ? name.capitalized : name
  }

  static func format(_ value: Double?, _ format: StatFormat) -> String {
    guard let value else { return "" }

    switch format {
    case .count: return Int(value.rounded()).formatted()
    case .percent: return value.formatted(.percent.precision(.fractionLength(1)))
    case .decimal: return value.formatted(.number.precision(.fractionLength(0)))
    case .duration: return Duration.seconds(value.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    }
  }

  private static func columns(_ kind: StatsBreakdown.Kind) -> [LocalizedStringResource] {
    switch kind {
    case .projects: [.statsStatWorkingTime, .statsStatPrompts, .statsStatOutputTokens]
    case .models: [.statsColumnReplies, .statsStatOutputTokens, .statsStatCacheHits]
    case .efforts: [.statsColumnReplies]
    case .tools: [.statsColumnCalls, .statsColumnFailures, .statsColumnAsked]
    case .mcpServers, .skills, .agentTypes: [.statsColumnCalls]
    case .askedCommands: [.statsColumnAsked]
    case .hours: [.statsStatWorkingTime]
    case .apps: [.statsStatSessions]
    }
  }

  private static func title(_ kind: StatsBreakdown.Kind) -> LocalizedStringResource {
    switch kind {
    case .projects: .statsBreakdownProjects
    case .models: .statsBreakdownModels
    case .efforts: .statsBreakdownEfforts
    case .tools: .statsBreakdownTools
    case .mcpServers: .statsBreakdownMcpServers
    case .skills: .statsBreakdownSkills
    case .agentTypes: .statsBreakdownAgentTypes
    case .askedCommands: .statsBreakdownAskedCommands
    case .hours: .statsBreakdownHours
    case .apps: .statsBreakdownApps
    }
  }

  private static func title(_ group: Stat.Group) -> LocalizedStringResource {
    switch group {
    case .output: .statsGroupOutput
    case .habits: .statsGroupHabits
    case .efficiency: .statsGroupEfficiency
    case .other: .statsGroupOther
    }
  }

  private static func label(_ stat: Stat) -> LocalizedStringResource {
    switch stat {
    case .workingTime: .statsStatWorkingTime
    case .prompts: .statsStatPrompts
    case .longestRun: .statsStatLongestRun
    case .agents: .statsStatAgents
    case .activeDays: .statsStatActiveDays
    case .streak: .statsStatStreak
    case .cacheHits: .statsStatCacheHits
    case .toolFailures: .statsStatToolFailures
    case .permissionPrompts: .statsStatPermissionPrompts
    case .medianTurn: .statsStatMedianTurn
    case .turns: .statsStatTurns
    case .sessions: .statsStatSessions
    case .outputTokens: .statsStatOutputTokens
    case .thinkingShare: .statsStatThinkingShare
    case .outputPerTurn: .statsStatOutputPerTurn
    case .slowTurn: .statsStatSlowTurn
    case .compactions: .statsStatCompactions
    case .apiErrors: .statsStatApiErrors
    case .interruptions: .statsStatInterruptions
    case .rejections: .statsStatRejections
    case .questions: .statsStatQuestions
    case .webSearches: .statsStatWebSearches
    case .webFetches: .statsStatWebFetches
    case .fastShare: .statsStatFastShare
    }
  }
}
