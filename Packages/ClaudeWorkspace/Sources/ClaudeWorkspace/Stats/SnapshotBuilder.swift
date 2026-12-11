import Foundation
import StatsSnapshot

/// Pure functions from merged days to what the widgets draw.
enum SnapshotBuilder {
  /// Each tile's value over the last 7 days and its series over the last 14, ending with `today`.
  static func efficiency(_ days: [String: DayStats], today: Date, calendar: Calendar) -> EfficiencySection {
    let keys = dayKeys(14, endingAt: today, calendar: calendar)
    let daily = keys.map { days[$0] ?? DayStats() }
    var week = DayStats()

    for day in daily.suffix(7) { week.add(day) }

    let tiles = EfficiencyTile.Kind.allCases.map { kind in EfficiencyTile(kind: kind, value: value(kind, week), series: daily.map { value(kind, $0) }) }
    let mostAsked = week.askedCommands.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(5).map { AskedCommand(command: $0.key, count: $0.value) }
    return EfficiencySection(tiles: tiles, mostAsked: mostAsked)
  }

  static func value(_ kind: EfficiencyTile.Kind, _ day: DayStats) -> Double? {
    switch kind {
    case .cacheHits:
      let total = day.inputTokens + day.cacheReadTokens + day.cacheWriteTokens
      return total == 0 ? nil : Double(day.cacheReadTokens) / Double(total)
    case .toolFailures:
      return day.toolResults == 0 ? nil : Double(day.toolErrors) / Double(day.toolResults)
    case .permissionPrompts:
      return Double(day.permissionPrompts)
    case .medianTurn:
      return median(day.turnSeconds)
    }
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
