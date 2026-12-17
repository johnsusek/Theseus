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
}
