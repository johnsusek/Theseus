import Foundation

/// Pure functions from per-project days to what the Stats window draws.
enum ReportBuilder {
  static let historyDays = 84

  /// `projects` maps a project's path to its days, keyed `yyyy-MM-dd`.
  static func report(_ projects: [String: [String: DayStats]], today: Date, calendar: Calendar) -> StatsReport {
    let keys = dayKeys(historyDays, endingAt: today, calendar: calendar)
    var merged: [String: DayStats] = [:]

    for days in projects.values {
      for key in keys {
        if let day = days[key] { merged[key, default: DayStats()].add(day) }
      }
    }

    let daily = keys.map { merged[$0] ?? DayStats() }
    let periods = Dictionary(uniqueKeysWithValues: StatsPeriod.allCases.map { period in (period, sum(daily.suffix(period.days))) })
    let rows = Stat.allCases.map { stat in
      guard stat != .streak else { return StatsRow(stat: stat, values: [.today: Double(streak(daily))], daily: []) }

      return StatsRow(stat: stat, values: periodValues(stat, daily: daily), daily: daily.map { value(stat, $0) })
    }
    let breakdowns = Dictionary(uniqueKeysWithValues: StatsPeriod.allCases.map { period in
      let projectDays = projects.mapValues { days in sum(keys.suffix(period.days).compactMap { days[$0] }) }
      return (period, breakdowns(periods[period] ?? DayStats(), projects: projectDays))
    })

    return StatsReport(rows: rows, breakdowns: breakdowns)
  }

  static func periodValues(_ stat: Stat, daily: [DayStats]) -> [StatsPeriod: Double] {
    var values: [StatsPeriod: Double] = [:]

    for period in StatsPeriod.allCases {
      let days = daily.suffix(period.days)
      values[period] = stat == .activeDays ? Double(days.count { $0.prompts > 0 }) : value(stat, sum(days))
    }

    return values
  }

  static func sum(_ days: some Sequence<DayStats>) -> DayStats { days.reduce(into: DayStats()) { $0.add($1) } }

  /// One stat over merged days; nil when those days have nothing to measure.
  static func value(_ stat: Stat, _ day: DayStats) -> Double? {
    let tokens = day.totalTokens

    switch stat {
    case .workingTime: return day.workingSeconds
    case .prompts: return Double(day.prompts)
    case .longestRun: return day.turnSeconds.isEmpty ? nil : day.longestRunSeconds
    case .agents: return Double(day.agentTypes.values.reduce(0, +))
    case .activeDays: return day.prompts > 0 ? 1 : 0
    case .streak: return nil
    case .cacheHits: return ratio(tokens.cacheRead, tokens.input + tokens.cacheRead + tokens.cacheWrite)
    case .toolFailures: return ratio(day.toolErrors, day.toolResults)
    case .permissionPrompts: return Double(day.permissionPrompts)
    case .medianTurn: return median(day.turnSeconds)
    case .turns: return Double(day.turns)
    case .sessions: return Double(day.sessions.values.reduce(0, +))
    case .outputTokens: return Double(tokens.output)
    case .thinkingShare: return ratio(tokens.thinking, tokens.output)
    case .outputPerTurn: return ratio(tokens.output, day.turns)
    case .slowTurn: return percentile(day.turnSeconds, 0.9)
    case .compactions: return Double(day.compactions)
    case .apiErrors: return Double(day.apiErrors)
    case .interruptions: return Double(day.interruptions)
    case .rejections: return Double(day.rejections)
    case .questions: return Double(day.tools["AskUserQuestion"]?.calls ?? 0)
    case .webSearches: return Double(day.tools["WebSearch"]?.calls ?? 0)
    case .webFetches: return Double(day.tools["WebFetch"]?.calls ?? 0)
    case .fastShare: return ratio(day.fastReplies, day.timedReplies)
    }
  }

  static func ratio(_ part: Int, _ whole: Int) -> Double? { whole == 0 ? nil : Double(part) / Double(whole) }

  /// The nearest-rank percentile.
  static func percentile(_ values: [Double], _ fraction: Double) -> Double? {
    guard !values.isEmpty else { return nil }

    let sorted = values.sorted()
    return sorted[max(Int((fraction * Double(sorted.count)).rounded(.up)) - 1, 0)]
  }

  /// Consecutive days with a prompt ending today, or yesterday when today has none yet. `daily` runs oldest first and ends today.
  static func streak(_ daily: [DayStats]) -> Int {
    var days = daily[...]

    if days.last?.prompts == 0 { days = days.dropLast() }

    return days.reversed().prefix { $0.prompts > 0 }.count
  }

  /// A model's name is the word after `claude-`, capitalized: `claude-opus-5-5` reads Opus.
  static func modelName(_ id: String) -> String {
    let rest = id.hasPrefix("claude-") ? id.dropFirst(7) : Substring(id)
    return (rest.split(separator: "-").first.map(String.init) ?? id).capitalized
  }

  static func breakdowns(_ total: DayStats, projects: [String: DayStats]) -> [StatsBreakdown] {
    var models: [String: DayStats.Tokens] = [:]
    var servers: [String: Int] = [:]

    for (id, tokens) in total.tokens { models[modelName(id), default: DayStats.Tokens()].add(tokens) }

    for (name, counts) in total.tools where name.hasPrefix("mcp__") {
      let server = name.dropFirst(5).components(separatedBy: "__").first ?? name
      servers[server, default: 0] += counts.calls
    }

    func counts(_ kind: StatsBreakdown.Kind, _ values: [String: Int], limit: Int? = nil) -> StatsBreakdown {
      sorted(StatsBreakdown(kind: kind, rows: values.map { StatsBreakdown.Row(name: $0.key, values: [Double($0.value)]) }), limit: limit)
    }

    let projectRows = projects.filter { $0.value.turns > 0 || $0.value.totalTokens.replies > 0 }.map { path, day in
      StatsBreakdown.Row(name: path.isEmpty ? "" : URL(filePath: path).lastPathComponent, detail: path, values: [day.workingSeconds, Double(day.prompts), Double(day.totalTokens.output)])
    }
    let modelRows = models.map { name, tokens in
      StatsBreakdown.Row(name: name, values: [Double(tokens.replies), Double(tokens.output), ratio(tokens.cacheRead, tokens.input + tokens.cacheRead + tokens.cacheWrite)])
    }
    let toolRows = total.tools.map { name, counts in StatsBreakdown.Row(name: name, values: [Double(counts.calls), Double(counts.failures), Double(counts.asked)]) }
    let hourRows = total.hours.enumerated().map { StatsBreakdown.Row(name: String($0.offset), values: [$0.element]) }

    return [
      sorted(StatsBreakdown(kind: .projects, rows: projectRows)),
      sorted(StatsBreakdown(kind: .models, rows: modelRows)),
      counts(.efforts, total.efforts),
      sorted(StatsBreakdown(kind: .tools, rows: toolRows)),
      counts(.mcpServers, servers),
      counts(.skills, total.skills),
      counts(.agentTypes, total.agentTypes),
      counts(.askedCommands, total.askedCommands, limit: 20),
      StatsBreakdown(kind: .hours, rows: hourRows),
      counts(.apps, total.sessions)
    ]
  }

  /// Largest first value first, ties by name.
  static func sorted(_ breakdown: StatsBreakdown, limit: Int? = nil) -> StatsBreakdown {
    let rows = breakdown.rows.sorted { left, right in
      let leftValue: Double = left.values.first.flatMap(\.self) ?? 0
      let rightValue: Double = right.values.first.flatMap(\.self) ?? 0
      return leftValue == rightValue ? left.name < right.name : leftValue > rightValue
    }
    return StatsBreakdown(kind: breakdown.kind, rows: limit.map { Array(rows.prefix($0)) } ?? rows)
  }

  static func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }

    let sorted = values.sorted()
    let middle = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
  }

  /// The keys of `count` days ending with the day of `date`, oldest first.
  static func dayKeys(_ count: Int, endingAt date: Date, calendar: Calendar) -> [String] {
    let today = calendar.startOfDay(for: date)
    return (0..<count).reversed().compactMap { offset in calendar.date(byAdding: .day, value: -offset, to: today).map { DayStats.key($0, calendar: calendar) } }
  }
}
