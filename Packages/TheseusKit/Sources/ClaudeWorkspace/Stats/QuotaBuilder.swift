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

  /// Credits left since the current window filled, and where the spend of the last 24 hours (or since the fill, when that is later)
  /// leaves them at the reset. Credits left is each reading's `creditsLeft`, so a purchase, a raised cap or a new month steps it up,
  /// and the rate counts only rises in spent. Nil when the window is not full or no credits were read with a balance.
  static func credits(_ lines: [UsageHistory.Line], window: Window, now: Date) -> CreditsBurn? {
    guard window.resets > now, window.final >= 100, let filledAt = window.lines.first(where: { $0.percent >= 100 })?.at else { return nil }

    let readings = lines.filter { $0.kind == "credits" && $0.spent != nil && $0.creditsLeft != nil }.sorted { $0.at < $1.at }
    let atFill = readings.last { $0.at <= filledAt }
    let since = readings.filter { $0.at > filledAt }
    guard let latest = since.last ?? atFill else { return nil }

    let left = { (line: UsageHistory.Line) in line.creditsLeft ?? 0 }
    let hours = { (date: Date) in date.timeIntervalSince(filledAt) / 3600 }
    let elapsed = hours(now)
    let remaining = left(latest)
    let points = [CreditsBurn.Point(hours: 0, credits: left(atFill ?? since[0]))] + since.map { CreditsBurn.Point(hours: hours($0.at), credits: left($0)) } + [CreditsBurn.Point(hours: elapsed, credits: remaining)]

    let start = max(filledAt, now.addingTimeInterval(-86400))
    let all = [atFill].compactMap { $0 } + since
    let span = [all.last { $0.at <= start }].compactMap { $0 } + all.filter { $0.at > start }
    let spent = zip(span, span.dropFirst()).reduce(0.0) { total, pair in total + max((pair.1.spent ?? 0) - (pair.0.spent ?? 0), 0) }
    let rate = elapsed > 0 ? spent / (now.timeIntervalSince(start) / 3600) : 0
    let total = hours(window.resets)
    let empty = rate > 0 ? elapsed + remaining / rate : .infinity
    let end = min(empty, total)
    let projection = [CreditsBurn.Point(hours: elapsed, credits: remaining), CreditsBurn.Point(hours: end, credits: max(remaining - rate * (end - elapsed), 0))]
    return CreditsBurn(filledAt: filledAt, resets: window.resets, points: points, projection: projection, runsOut: empty < total ? filledAt.addingTimeInterval(empty * 3600) : nil)
  }
}
