import Foundation
import StatsSnapshot

/// One transcript's slices and turns, with what files them.
struct QuotaSource: Sendable {
  var project: String
  var sessionId: String
  var agentType: String?
  var buckets: [Int: [String: Bucket]]
  var turns: [TurnCost]
}

/// Pure functions from the usage history and the transcripts' slices to the quota pages.
enum QuotaBuilder {
  static let historyDays = 28

  /// One limit's readings in one window, oldest first.
  struct Window {
    var limit: LimitID
    var resets: Date
    var length: TimeInterval
    var lines: [UsageHistory.Line]

    var start: Date { resets.addingTimeInterval(-length) }
    var final: Double { lines.last?.percent ?? 0 }
  }

  /// Every slice of every transcript merged, in time order, with running sums so any span adds up in two lookups.
  struct Timeline {
    var starts: [Int] = []
    var weighted: [[ModelFamily: Double]] = [[:]]
    var working: [[ModelFamily: Double]] = [[:]]

    init(_ sources: [QuotaSource]) {
      var merged: [Int: [String: Bucket]] = [:]

      for source in sources {
        for (start, models) in source.buckets {
          for (model, bucket) in models { merged[start, default: [:]][model, default: Bucket()].add(bucket) }
        }
      }

      for start in merged.keys.sorted() {
        var weight = weighted.last ?? [:]
        var seconds = working.last ?? [:]

        for (model, bucket) in merged[start] ?? [:] {
          let family = ModelFamily(model: model)
          weight[family, default: 0] += bucket.tokens.weighted(model: model) / 1_000_000
          seconds[family, default: 0] += bucket.workingSeconds
        }

        starts.append(start)
        weighted.append(weight)
        working.append(seconds)
      }
    }

    private func index(_ date: Date) -> Int {
      let target = Int(date.timeIntervalSince1970)
      var low = 0
      var high = starts.count

      while low < high {
        let middle = (low + high) / 2
        if starts[middle] < target { low = middle + 1 } else { high = middle }
      }

      return low
    }

    private func span(_ sums: [[ModelFamily: Double]], from: Date, to: Date) -> [ModelFamily: Double] {
      let first = sums[index(from)]
      return sums[index(to)].reduce(into: [:]) { result, entry in
        let value = entry.value - (first[entry.key] ?? 0)
        if value > 0 { result[entry.key] = value }
      }
    }

    /// Millions of price-weighted tokens in slices starting in `from..<to`.
    func weighted(from: Date, to: Date) -> [ModelFamily: Double] { span(weighted, from: from, to: to) }

    /// Working hours in slices starting in `from..<to`.
    func hours(from: Date, to: Date) -> [ModelFamily: Double] { span(working, from: from, to: to).mapValues { $0 / 3600 } }
  }

  static func report(_ sources: [QuotaSource], lines: [UsageHistory.Line], now: Date, calendar: Calendar) -> QuotaReport {
    let windows = group(lines)
    let timeline = Timeline(sources)
    let weekly = windows.filter { $0.limit == .weekly }
    let fable = windows.filter { $0.limit.kind == "weekly_scoped" && ModelFamily(model: $0.limit.scope?.lowercased() ?? "") == .fable }
    var intervals = self.intervals(weekly, timeline: timeline)
    let rate = fit(intervals, fable: self.intervals(fable, timeline: timeline))

    if !rate.coefficients.isEmpty {
      for index in intervals.indices { intervals[index].predicted = intervals[index].weighted.reduce(0) { $0 + $1.value * (rate.coefficients[$1.key] ?? 0) } }
    }

    let burnLimits = [LimitID.weekly] + Set(windows.filter { $0.limit.kind == "weekly_scoped" }.map(\.limit)).sorted { ($0.scope ?? "") < ($1.scope ?? "") }
    let sessions = windows.filter { $0.limit == .session }
    let days = (0..<historyDays).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: now)) }
    let spans = StatsPeriod.allCases.map { period in (period, days[historyDays - period.days]) }
    let totals = rate.isReady ? localTotals(sources, spans: spans, rate: rate, now: now, calendar: calendar) : (daily: [:], periods: [:])
    let daily = rate.isReady ? days : []

    return QuotaReport(
      burn: burnLimits.map { limit in burn(windows.filter { $0.limit == limit }, limit: limit, now: now) },
      perHour: perHour(weekly: weekly, fable: fable, intervals: intervals, timeline: timeline, rate: rate, now: now, calendar: calendar),
      weeks: weekly.map { week in
        let full = sessions.filter { $0.resets > week.start && $0.resets <= week.resets && $0.final >= 100 }.count
        let lockedAt = week.lines.first { $0.percent >= 100 }?.at
        return WeekWindow(resets: week.resets, finalPercent: week.final, isCurrent: week.resets > now, lockoutHours: lockedAt.map { max(min(now, week.resets).timeIntervalSince($0), 0) / 3600 } ?? 0, fullSessions: full)
      },
      sessions: sessions.filter { $0.resets > days[0] }.map { SessionWindow(start: $0.start, end: $0.resets, finalPercent: $0.final) },
      rate: rate,
      intervals: intervals,
      dailyPoints: daily.map { DailyPoints(day: $0, points: totals.daily[$0]?.families ?? [:]) },
      dailyWaste: daily.map { DailyWaste(day: $0, points: totals.daily[$0]?.waste ?? [:]) },
      periods: Dictionary(uniqueKeysWithValues: spans.map { period, start in
        let inside = intervals.filter { $0.end >= start && $0.end <= now }
        return (period, (totals.periods[period] ?? PeriodTotals()).report(inside, rateReady: rate.isReady))
      }),
      days: days
    )
  }

  static func group(_ lines: [UsageHistory.Line]) -> [Window] {
    var windows: [String: Window] = [:]

    for line in lines.sorted(by: { $0.at < $1.at }) {
      guard let reported = line.resetsAt else { continue }

      // One window's resets can differ by a second between readings, so they round to the minute.
      let resets = Date(timeIntervalSince1970: (reported.timeIntervalSince1970 / 60).rounded() * 60)

      let length: TimeInterval = line.kind == "session" ? 5 * 3600 : 7 * 86400
      windows["\(line.key)@\(resets.timeIntervalSince1970)", default: Window(limit: LimitID(kind: line.kind, scope: line.scope), resets: resets, length: length, lines: [])].lines.append(line)
    }

    return windows.values.sorted { $0.resets < $1.resets }
  }

  static func intervals(_ windows: [Window], timeline: Timeline) -> [QuotaInterval] {
    windows.flatMap { window in
      zip(window.lines, window.lines.dropFirst()).map { previous, next in
        QuotaInterval(start: previous.at, end: next.at, points: max(next.percent - previous.percent, 0), weighted: timeline.weighted(from: previous.at, to: next.at))
      }
    }
  }

  /// A non-negative least squares fit of points on weighted tokens, one coefficient per family, over intervals with local tokens.
  static func fit(_ intervals: [QuotaInterval], fable: [QuotaInterval]) -> ExchangeRate {
    let local = intervals.filter { !$0.isOffMac }
    let families = ModelFamily.allCases.filter { family in local.contains { ($0.weighted[family] ?? 0) > 0 } }
    let rows = local.map { interval in families.map { interval.weighted[$0] ?? 0 } }
    let targets = local.map(\.points)
    let coefficients = nonNegativeFit(rows, targets)
    let residuals = zip(rows, targets).map { row, target in target - zip(row, coefficients).reduce(0) { $0 + $1.0 * $1.1 } }
    // The fit has no intercept (no tokens, no points), so its R² is taken around zero rather than the mean.
    let total = targets.reduce(0) { $0 + $1 * $1 }
    let fableRows = fable.compactMap { interval in interval.weighted[.fable].map { ($0, interval.points) } }
    let fableSquares = fableRows.reduce(0) { $0 + $1.0 * $1.0 }

    return ExchangeRate(
      coefficients: Dictionary(uniqueKeysWithValues: zip(families, coefficients).map { ($0, $1) }),
      fableOwn: fableSquares > 0 ? fableRows.reduce(0) { $0 + $1.0 * $1.1 } / fableSquares : nil,
      fit: total > 0 ? 1 - residuals.reduce(0) { $0 + $1 * $1 } / total : nil,
      intervals: local.count
    )
  }

  /// Coordinate descent with each coefficient clamped at zero; few columns and a few thousand rows converge well inside the passes.
  static func nonNegativeFit(_ rows: [[Double]], _ targets: [Double]) -> [Double] {
    let width = rows.first?.count ?? 0
    var coefficients = [Double](repeating: 0, count: width)
    var residual = targets
    let norms = (0..<width).map { column in rows.reduce(0) { $0 + $1[column] * $1[column] } }

    for _ in 0..<500 {
      for column in 0..<width where norms[column] > 0 {
        let gradient = zip(rows, residual).reduce(0) { $0 + $1.0[column] * $1.1 }
        let step = max(0, coefficients[column] + gradient / norms[column]) - coefficients[column]

        guard step != 0 else { continue }

        for index in rows.indices { residual[index] -= step * rows[index][column] }

        coefficients[column] += step
      }
    }

    return coefficients
  }

  /// The last five windows, the current one held at its latest reading until now, and a forecast at the rate of the last 24 hours (or
  /// of the window so far, when it is younger), so nights and idle stretches count without knowing anyone's working hours.
  static func burn(_ windows: [Window], limit: LimitID, now: Date) -> BurnCurve {
    let shown = windows.suffix(5).map { window in
      let isCurrent = window.resets > now
      var points = [BurnCurve.Point(hours: 0, percent: 0)] + window.lines.map { BurnCurve.Point(hours: $0.at.timeIntervalSince(window.start) / 3600, percent: $0.percent) }

      if isCurrent { points.append(BurnCurve.Point(hours: now.timeIntervalSince(window.start) / 3600, percent: window.final)) }

      return BurnCurve.Window(start: window.start, resets: window.resets, points: points, isCurrent: isCurrent)
    }

    let length = windows.last?.length ?? 7 * 86400
    guard let current = windows.last, current.resets > now, now > current.start else { return BurnCurve(limit: limit, length: length, windows: shown, projection: [], runsOut: nil) }

    // The rate is the last day's for a week, the last hour's for a 5-hour session.
    let since = max(current.start, now.addingTimeInterval(length > 86400 ? -86400 : -3600))
    let before = current.lines.last { $0.at <= since }?.percent ?? 0
    let rate = max(current.final - before, 0) / (now.timeIntervalSince(since) / 3600)
    let elapsed = now.timeIntervalSince(current.start) / 3600
    let total = current.length / 3600
    let full = rate > 0 ? elapsed + max(100 - current.final, 0) / rate : .infinity
    let end = min(full, total)
    let projection = [BurnCurve.Point(hours: elapsed, percent: current.final), BurnCurve.Point(hours: end, percent: min(current.final + rate * (end - elapsed), 100))]
    return BurnCurve(limit: limit, length: length, windows: shown, projection: projection, runsOut: full < total ? current.start.addingTimeInterval(full * 3600) : nil)
  }

  static func perHour(weekly: [Window], fable: [Window], intervals: [QuotaInterval], timeline: Timeline, rate: ExchangeRate, now: Date, calendar: Calendar) -> [PerHourTile] {
    let today = calendar.startOfDay(for: now)
    let total = { (hours: [ModelFamily: Double]) in hours.values.reduce(0, +) }
    var tiles = [PerHourTile(span: .today, family: nil, ownLimit: false, points: intervals.filter { $0.end >= today }.reduce(0) { $0 + $1.points }, hours: total(timeline.hours(from: today, to: now)))]

    if let current = weekly.last, current.resets > now {
      let hours = timeline.hours(from: current.start, to: now)
      tiles.append(PerHourTile(span: .window, family: nil, ownLimit: false, points: current.final, hours: total(hours)))

      if let own = fable.last, own.resets > now { tiles.append(PerHourTile(span: .window, family: .fable, ownLimit: true, points: own.final, hours: hours[.fable] ?? 0)) }

      if rate.isReady {
        let weighted = timeline.weighted(from: current.start, to: now)
        tiles += ModelFamily.allCases.compactMap { family in
          guard let spent = weighted[family], let coefficient = rate.coefficients[family] else { return nil }

          return PerHourTile(span: .window, family: family, ownLimit: false, points: spent * coefficient, hours: hours[family] ?? 0)
        }
      }
    }

    if let last = weekly.last(where: { $0.resets <= now }) {
      tiles.append(PerHourTile(span: .lastWindow, family: nil, ownLimit: false, points: last.final, hours: total(timeline.hours(from: last.start, to: last.resets))))
    }

    return tiles
  }

  private struct Points {
    var families: [ModelFamily: Double] = [:]
    var waste: [WasteKind: Double] = [:]
  }

  private struct PeriodTotals {
    var points = Points()
    var skills: [String: Double] = [:]
    var projects: [String: Double] = [:]
    var conversations: [String: (project: String, points: Double)] = [:]
    var agentTypes: [String: Double] = [:]
    var turns: [QuotaPeriod.Turn] = []

    func report(_ intervals: [QuotaInterval], rateReady: Bool) -> QuotaPeriod {
      let idle = intervals.filter(\.isOffMac).reduce(0) { $0 + $1.points }
      let excess = rateReady ? intervals.filter { !$0.isOffMac }.reduce(0) { $0 + max($1.points - ($1.predicted ?? 0), 0) } : nil
      let sorted = { (shares: [QuotaPeriod.Share]) in shares.filter { $0.points > 0 }.sorted { $0.points == $1.points ? $0.name < $1.name : $0.points > $1.points } }
      return QuotaPeriod(
        offMacIdle: idle,
        offMacExcess: excess,
        projects: sorted(projects.map { QuotaPeriod.Share(name: $0.key.isEmpty ? "" : URL(filePath: $0.key).lastPathComponent, detail: $0.key, points: $0.value) }),
        conversations: Array(sorted(conversations.map { QuotaPeriod.Share(name: $0.value.project, detail: $0.key, points: $0.value.points) }).prefix(20)),
        models: sorted(points.families.map { QuotaPeriod.Share(name: $0.key.rawValue, points: $0.value) }),
        agentTypes: sorted(agentTypes.map { QuotaPeriod.Share(name: $0.key, points: $0.value) }),
        skills: sorted(skills.map { QuotaPeriod.Share(name: $0.key, points: $0.value) }),
        waste: points.waste,
        turns: Array(turns.sorted { $0.points > $1.points }.prefix(20))
      )
    }
  }

  private static func localTotals(_ sources: [QuotaSource], spans: [(StatsPeriod, Date)], rate: ExchangeRate, now: Date, calendar: Calendar) -> (daily: [Date: Points], periods: [StatsPeriod: PeriodTotals]) {
    let today = calendar.startOfDay(for: now)
    let first = Int((spans.map(\.1).min() ?? today).timeIntervalSince1970)
    let end = Int(now.timeIntervalSince1970)
    let tomorrow = Int((calendar.date(byAdding: .day, value: 1, to: today) ?? now).timeIntervalSince1970)
    let cutoffs = spans.map { ($0.0, Int($0.1.timeIntervalSince1970)) }
    let price = { (family: ModelFamily) in (rate.coefficients[family] ?? 0) / 1_000_000 }
    var daily: [Date: Points] = [:]
    var periods: [StatsPeriod: PeriodTotals] = [:]

    for source in sources {
      var spent: [StatsPeriod: Double] = [:]

      for (start, models) in source.buckets where start >= first && start < tomorrow {
        let day = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(start)))

        for (model, bucket) in models {
          let family = ModelFamily(model: model)
          let coefficient = price(family)
          let points = bucket.tokens.weighted(model: model) * coefficient
          let waste = bucket.waste.mapValues { $0.weighted(model: model) * coefficient }
          daily[day, default: Points()].families[family, default: 0] += points
          daily[day, default: Points()].waste.merge(waste, uniquingKeysWith: +)

          guard start < end else { continue }

          let skills = bucket.skills.mapValues { $0.weighted(model: model) * coefficient }

          for (period, cutoff) in cutoffs where start >= cutoff {
            spent[period, default: 0] += points
            periods[period, default: PeriodTotals()].points.families[family, default: 0] += points
            periods[period, default: PeriodTotals()].points.waste.merge(waste, uniquingKeysWith: +)
            periods[period, default: PeriodTotals()].skills.merge(skills, uniquingKeysWith: +)
          }
        }
      }

      for (period, start) in spans {
        guard let points = spent[period], points > 0 else { continue }

        periods[period, default: PeriodTotals()].projects[source.project, default: 0] += points
        periods[period, default: PeriodTotals()].conversations[source.sessionId, default: (source.project, 0)].points += points

        if let type = source.agentType { periods[period, default: PeriodTotals()].agentTypes[type, default: 0] += points }

        periods[period, default: PeriodTotals()].turns += source.turns.filter { $0.start >= start && $0.start < now }.map { turn in
          QuotaPeriod.Turn(start: turn.start, prompt: turn.prompt, sessionId: source.sessionId, project: source.project, points: turn.tokens.reduce(0) { $0 + $1.value.weighted(model: $1.key) * price(ModelFamily(model: $1.key)) })
        }
      }
    }

    return (daily, periods)
  }
}
