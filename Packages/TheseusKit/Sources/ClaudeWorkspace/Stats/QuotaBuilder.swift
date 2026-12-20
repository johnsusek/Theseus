import Foundation
import StatsSnapshot

/// Pure functions from the usage history to the widgets' burn curves.
enum QuotaBuilder {
  /// One limit's readings in one window, oldest first.
  struct Window {
    var limit: LimitID
    var resets: Date
    var length: TimeInterval
    var lines: [UsageHistory.Line]

    var start: Date { resets.addingTimeInterval(-length) }
    var final: Double { lines.last?.percent ?? 0 }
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

  /// The last five windows, the current one held at its latest reading until now, and a forecast. A week follows its usage profile at
  /// this week's pace, with a band from each earlier week's own shape; a 5-hour session follows its recent rate, halving each
  /// stretch's weight every hour back.
  static func burn(_ windows: [Window], limit: LimitID, now: Date) -> BurnCurve {
    let shown = windows.suffix(5).map { window in
      let isCurrent = window.resets > now
      var points = [BurnCurve.Point(hours: 0, percent: 0)] + window.lines.map { BurnCurve.Point(hours: $0.at.timeIntervalSince(window.start) / 3600, percent: $0.percent) }

      if isCurrent { points.append(BurnCurve.Point(hours: now.timeIntervalSince(window.start) / 3600, percent: window.final)) }

      return BurnCurve.Window(start: window.start, resets: window.resets, points: points, isCurrent: isCurrent)
    }

    let length = windows.last?.length ?? 7 * 86400
    guard let current = windows.last, current.resets > now, now > current.start else { return BurnCurve(limit: limit, length: length, windows: shown, projection: [], runsOut: nil, band: []) }

    let elapsed = now.timeIntervalSince(current.start) / 3600
    let total = current.length / 3600
    let room = max(100 - current.final, 0)
    let walk: (points: [(hours: Double, rise: Double)], reached: Double?)
    var band: [BurnCurve.Range] = []

    if length > 86400 {
      let profile = UsageProfile(windows, now: now)
      let pace = UsageProfile.pace(profile.hourly, percent: current.final, elapsed: elapsed)
      walk = UsageProfile.walk(from: elapsed, to: total, room: room) { pace * UsageProfile.mass(profile.hourly, from: elapsed, to: $0) }
      let weeks = profile.weeks.map { week in (week, UsageProfile.pace(week, percent: current.final, elapsed: elapsed)) }

      if !weeks.isEmpty {
        band = UsageProfile.steps(from: elapsed, to: total).map { hour in
          let rises = weeks.map { min(current.final + $0.1 * UsageProfile.mass($0.0, from: elapsed, to: hour), 100) }.sorted()
          let edge = Double(rises.count - 1)
          return BurnCurve.Range(hours: hour, low: rises[Int((edge * 0.2).rounded())], high: rises[Int((edge * 0.8).rounded())])
        }
      }
    } else {
      let marks: [(at: Date, percent: Double)] = [(current.start, 0)] + current.lines.map { ($0.at, $0.percent) } + [(now, current.final)]
      var rise = 0.0
      var span = 0.0

      for (before, after) in zip(marks, marks.dropFirst()) {
        let share = pow(0.5, now.timeIntervalSince(before.at.addingTimeInterval(after.at.timeIntervalSince(before.at) / 2)) / 3600)
        rise += max(after.percent - before.percent, 0) * share
        span += after.at.timeIntervalSince(before.at) / 3600 * share
      }

      let rate = span > 0 ? rise / span : 0
      walk = UsageProfile.walk(from: elapsed, to: total, room: room) { rate * ($0 - elapsed) }
    }

    let projection = walk.points.map { BurnCurve.Point(hours: $0.hours, percent: current.final + $0.rise) }
    return BurnCurve(limit: limit, length: length, windows: shown, projection: projection, runsOut: walk.reached.map { current.start.addingTimeInterval($0 * 3600) }, band: band)
  }

  /// Credits left since the current window filled, and where they stand at the reset if spending since the fill keeps to the
  /// limit's usage profile. Credits left is each reading's `creditsLeft`, so a purchase, a raised cap or a new month steps it up, and
  /// the spend counts only rises in spent. Nil when the window is not full or no credits were read with a balance.
  static func credits(_ lines: [UsageHistory.Line], windows: [Window], now: Date) -> CreditsBurn? {
    guard let window = windows.last, window.resets > now, window.final >= 100, let filledAt = window.lines.first(where: { $0.percent >= 100 })?.at else { return nil }

    let readings = lines.filter { $0.kind == "credits" && $0.spent != nil && $0.creditsLeft != nil }.sorted { $0.at < $1.at }
    let atFill = readings.last { $0.at <= filledAt }
    let since = readings.filter { $0.at > filledAt }
    guard let latest = since.last ?? atFill else { return nil }

    let left = { (line: UsageHistory.Line) in line.creditsLeft ?? 0 }
    let hours = { (date: Date) in date.timeIntervalSince(filledAt) / 3600 }
    let elapsed = hours(now)
    let remaining = left(latest)
    let points = [CreditsBurn.Point(hours: 0, credits: left(atFill ?? since[0]))] + since.map { CreditsBurn.Point(hours: hours($0.at), credits: left($0)) } + [CreditsBurn.Point(hours: elapsed, credits: remaining)]

    let all = [atFill].compactMap { $0 } + since
    let spent = zip(all, all.dropFirst()).reduce(0.0) { total, pair in total + max((pair.1.spent ?? 0) - (pair.0.spent ?? 0), 0) }

    // Credits per point of the profile since the fill, with at least three average hours expected so a fill just now doesn't swing it.
    let hourly = UsageProfile(windows, now: now).hourly
    let fill = filledAt.timeIntervalSince(window.start) / 3600
    let current = now.timeIntervalSince(window.start) / 3600
    let expected = max(UsageProfile.mass(hourly, from: fill, to: current), 3 * hourly.reduce(0, +) / Double(max(hourly.count, 1)))
    let perPoint = expected > 0 ? spent / expected : 0
    let walk = UsageProfile.walk(from: current, to: window.length / 3600, room: remaining) { perPoint * UsageProfile.mass(hourly, from: current, to: $0) }
    let projection = walk.points.map { CreditsBurn.Point(hours: $0.hours - fill, credits: remaining - $0.rise) }
    return CreditsBurn(filledAt: filledAt, resets: window.resets, points: points, projection: projection, runsOut: walk.reached.map { window.start.addingTimeInterval($0 * 3600) })
  }
}
