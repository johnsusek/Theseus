import Foundation

/// A limit's expected spend in each hour of its window, learned from the hours its history covers, recent hours counting more.
struct UsageProfile {
  /// Percent expected in each hour of a window, counted from its start.
  var hourly: [Double]
  /// Each completed window's own hours, with the hours its history misses taken from `hourly`; empty under two completed weeks.
  var weeks: [[Double]]

  /// An hour's weight halves every two weeks.
  static let halfLife: TimeInterval = 14 * 86400

  /// Each bin starts as half an hour spending at the rate that uses the whole limit by the reset, so a profile with little history
  /// stays near a straight line.
  static let prior = 0.5

  init(_ windows: [QuotaBuilder.Window], now: Date) {
    let hours = Int(((windows.last?.length ?? 7 * 86400) / 3600).rounded())
    let spent = windows.enumerated().map { index, window in Self.spent(in: window, isFirst: index == 0, now: now) }
    let completed = zip(windows, spent).filter { $0.0.resets <= now }.map(\.1)
    // A week's hours line up with the same hours of earlier weeks; under two completed weeks the hours of the day repeat instead.
    let period = hours > 24 && completed.count < 2 ? 24 : hours
    var total = [Double](repeating: Self.prior * 100 / Double(hours), count: period)
    var weight = [Double](repeating: Self.prior, count: period)

    for (window, hourly) in zip(windows, spent) {
      for (hour, value) in hourly.enumerated() {
        guard let value else { continue }

        let share = pow(0.5, now.timeIntervalSince(window.start.addingTimeInterval(Double(hour) * 3600)) / Self.halfLife)
        total[hour % period] += value * share
        weight[hour % period] += share
      }
    }

    let bins = zip(total, weight).map { $0.0 / $0.1 }
    let hourly = (0..<hours).map { bins[$0 % period] }
    self.hourly = hourly
    weeks = hours > 24 && completed.count >= 2 ? completed.map { week in week.enumerated().map { $0.element ?? hourly[$0.offset] } } : []
  }

  /// The percent each hour of a window added, nil where the history can't tell: before the first reading of a limit's first window
  /// (unless that reading is 0%), while the limit was full, and in the hour still running.
  static func spent(in window: QuotaBuilder.Window, isFirst: Bool, now: Date) -> [Double?] {
    let first = window.lines.first
    let known = isFirst && (first?.percent ?? 0) > 0 ? first?.at ?? window.resets : window.start
    let percent = { (date: Date) in window.lines.last { $0.at <= date }?.percent ?? 0 }

    return (0..<Int((window.length / 3600).rounded())).map { hour in
      let begin = window.start.addingTimeInterval(Double(hour) * 3600)
      let end = begin.addingTimeInterval(3600)
      guard begin >= known, end <= now, percent(begin) < 100 else { return nil }

      return max(percent(end) - percent(begin), 0)
    }
  }

  /// The spend from hour `start` to hour `end` of a window, counting part hours in proportion.
  static func mass(_ hourly: [Double], from start: Double, to end: Double) -> Double {
    guard end > start else { return 0 }

    return hourly.indices.reduce(0) { total, hour in total + hourly[hour] * max(min(end, Double(hour + 1)) - max(start, Double(hour)), 0) }
  }

  /// Percent so far against what `hourly` expected by now, pulled toward 1 by 5 points so the first hours of a window don't swing it.
  static func pace(_ hourly: [Double], percent: Double, elapsed: Double) -> Double { (percent + 5) / (mass(hourly, from: 0, to: elapsed) + 5) }

  /// Now, each whole hour after it and the end, in hours from the window's start.
  static func steps(from elapsed: Double, to total: Double) -> [Double] {
    [elapsed] + (Int(elapsed) + 1 ..< Int(total.rounded(.up))).map(Double.init) + [total]
  }

  /// The rise at each step until it reaches `room`, ending at the hour it does; the rise is linear between steps.
  static func walk(from elapsed: Double, to total: Double, room: Double, rise: (Double) -> Double) -> (points: [(hours: Double, rise: Double)], reached: Double?) {
    var points: [(hours: Double, rise: Double)] = []

    for hour in steps(from: elapsed, to: total) {
      let value = rise(hour)

      if value >= room, let last = points.last, value > last.rise {
        let reached = last.hours + (hour - last.hours) * (room - last.rise) / (value - last.rise)
        return (points + [(reached, room)], reached)
      }

      points.append((hour, value))
    }

    return (points, nil)
  }
}
