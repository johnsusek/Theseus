import ClaudeWorkspace
import Foundation

/// The quota pages' tables, formatted like the Activity pages' so Copy reads the same text.
extension StatsTables {
  static func points(_ value: Double) -> String { (value / 100).formatted(.percent.precision(.fractionLength(1))) }

  static func weeks(_ weeks: [WeekWindow]) -> StatsTable {
    let columns = [String(localized: .statsWeeksUsed), String(localized: .statsWeeksUnspent), String(localized: .statsWeeksLockout), String(localized: .statsWeeksFullSessions)]
    let lines = weeks.reversed().map { week in
      StatsLine(
        id: "week.\(week.resets.timeIntervalSince1970)",
        name: week.isCurrent ? String(localized: .statsWeeksCurrent) : week.resets.formatted(date: .abbreviated, time: .omitted),
        cells: [points(week.finalPercent), week.isCurrent ? "" : points(max(100 - week.finalPercent, 0)), format(week.lockoutHours * 3600, .duration), week.fullSessions.formatted()]
      )
    }
    return StatsTable(id: "weeks", title: String(localized: .statsChartWeeks), columns: columns, lines: lines)
  }

  /// Shares of the week, largest first, each with a bar against the largest.
  static func shares(_ id: String, title: String, _ shares: [QuotaPeriod.Share], name: (QuotaPeriod.Share) -> String = { $0.name }, opens: Bool = false) -> StatsTable {
    let largest = shares.first?.points ?? 0
    let lines = shares.enumerated().map { index, share in
      StatsLine(id: "\(id).\(index)", name: share.name.isEmpty ? String(localized: .statsUnknown) : name(share), help: share.detail, cells: [points(share.points)], bar: largest > 0 ? share.points / largest : nil, session: opens ? share.detail : nil)
    }
    return StatsTable(id: id, title: title, columns: [String(localized: .statsColumnShare)], lines: lines)
  }

  static func turns(_ turns: [QuotaPeriod.Turn], title: (String) -> String?) -> StatsTable {
    let lines = turns.enumerated().map { index, turn in
      StatsLine(id: "turn.\(index)", name: turn.prompt ?? title(turn.sessionId) ?? String(localized: .statsUnknown), help: title(turn.sessionId), cells: [turn.start.formatted(date: .abbreviated, time: .shortened), points(turn.points)], session: turn.sessionId)
    }
    return StatsTable(id: "turns", title: String(localized: .statsTurns), columns: [String(localized: .statsColumnStarted), String(localized: .statsColumnShare)], lines: lines)
  }

  static func waste(_ waste: [WasteKind: Double]) -> StatsTable {
    let total = waste.values.reduce(0, +)
    let lines = WasteKind.allCases.map { kind in
      StatsLine(id: "waste.\(kind.rawValue)", name: String(localized: QuotaStyle.title(kind)), cells: [points(waste[kind] ?? 0)], bar: total > 0 ? (waste[kind] ?? 0) / total : nil)
    }
    return StatsTable(id: "waste", title: String(localized: .statsPageWaste), columns: [String(localized: .statsColumnShare)], lines: lines)
  }

  static func rate(_ rate: ExchangeRate, period: QuotaPeriod?) -> StatsTable {
    var lines = ModelFamily.allCases.compactMap { family in
      rate.coefficients[family].map { StatsLine(id: "rate.\(family.rawValue)", name: String(localized: QuotaStyle.title(family)), cells: [$0.formatted(.number.precision(.fractionLength(2)))]) }
    }

    if let own = rate.fableOwn { lines.append(StatsLine(id: "rate.fableOwn", name: String(localized: .statsRateFableOwn), cells: [own.formatted(.number.precision(.fractionLength(2)))])) }

    lines.append(StatsLine(id: "rate.fit", name: String(localized: .statsRateFit), cells: [rate.fit?.formatted(.number.precision(.fractionLength(2))) ?? ""]))
    lines.append(StatsLine(id: "rate.intervals", name: String(localized: .statsRateIntervals), cells: [rate.intervals.formatted()]))

    if let period {
      lines.append(StatsLine(id: "rate.idle", name: String(localized: .statsOffMacIdle), cells: [points(period.offMacIdle)]))
      lines.append(StatsLine(id: "rate.excess", name: String(localized: .statsOffMacExcess), cells: [period.offMacExcess.map(points) ?? ""]))
    }

    return StatsTable(id: "rate", title: String(localized: .statsPageRate), columns: [String(localized: .statsColumnValue)], lines: lines)
  }
}
