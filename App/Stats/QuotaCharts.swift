import Charts
import ClaudeWorkspace
import SwiftUI

/// A chart's place when it has nothing to draw yet.
struct ChartPlaceholder: View {
  let text: String
  var height: CGFloat = 120

  var body: some View {
    Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: height)
  }
}

/// A color swatch and a name, for legends the charts draw themselves.
struct LegendItem: View {
  let title: String
  let color: Color
  var dashed = false

  var body: some View {
    HStack(spacing: 5) {
      Path { path in
        path.move(to: CGPoint(x: 0, y: 4))
        path.addLine(to: CGPoint(x: 16, y: 4))
      }
      .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [3, 3] : []))
      .frame(width: 16, height: 8)

      Text(title)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
  }
}

/// A weekly limit's percent against hours into its window: earlier windows muted, the current one in the accent color and its pace
/// dashed out to 100% or the reset. Hovering reads the current window and the earlier windows' average at that hour.
struct BurnChart: View {
  let curve: BurnCurve
  @State private var hovered: Double?

  private var current: BurnCurve.Window? { curve.windows.last { $0.isCurrent } }
  private var earlier: [BurnCurve.Window] { curve.windows.filter { !$0.isCurrent } }
  private var start: Date { (current ?? curve.windows.last).map { $0.resets.addingTimeInterval(-7 * 86400) } ?? .now }

  /// The percent a window had reached by `hours`, holding each reading until the next.
  private func percent(_ window: BurnCurve.Window, at hours: Double) -> Double? {
    // The current window has no reading past its latest yet.
    guard let last = window.points.last, !window.isCurrent || hours <= last.hours else { return nil }

    return window.points.last { $0.hours <= hours }?.percent
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(curve.limit.scope ?? String(localized: .statsLimitAllModels)).font(.headline)

      Chart {
        RuleMark(y: .value(String(localized: .statsAxisPercent), 100)).foregroundStyle(.tertiary).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))

        ForEach(curve.windows) { window in
          ForEach(Array(window.points.enumerated()), id: \.offset) { _, point in
            LineMark(x: .value(String(localized: .statsAxisHours), point.hours), y: .value(String(localized: .statsAxisPercent), point.percent), series: .value(String(localized: .statsChartWindow), window.resets.timeIntervalSince1970))
              .foregroundStyle(window.isCurrent ? Color.accentColor : Color(nsColor: .tertiaryLabelColor))
              .lineStyle(StrokeStyle(lineWidth: window.isCurrent ? 2 : 1.5))
              .interpolationMethod(.stepEnd)
          }
        }

        ForEach(Array(curve.projection.enumerated()), id: \.offset) { _, point in
          LineMark(x: .value(String(localized: .statsAxisHours), point.hours), y: .value(String(localized: .statsAxisPercent), point.percent), series: .value(String(localized: .statsChartWindow), "projection"))
            .foregroundStyle(Color.accentColor)
            .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 4]))
        }

        if let hovered {
          RuleMark(x: .value(String(localized: .statsAxisHours), hovered))
            .foregroundStyle(.tertiary)
            .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) { readout(hovered) }
        }
      }
      .chartXScale(domain: 0...168)
      .chartYScale(domain: 0...100)
      .chartXAxis {
        AxisMarks(values: Array(stride(from: 0.0, through: 168, by: 24))) { value in
          AxisGridLine()
          AxisValueLabel { if let hours = value.as(Double.self), hours < 168 { Text(start.addingTimeInterval(hours * 3600).formatted(.dateTime.weekday(.abbreviated))) } }
        }
      }
      .chartYAxis { AxisMarks(values: [0, 25, 50, 75, 100]) { AxisGridLine(); AxisValueLabel(format: Decimal.FormatStyle.Percent.percent.scale(1)) } }
      .chartXSelection(value: $hovered)
      .frame(height: 170)

      HStack(spacing: 14) {
        LegendItem(title: String(localized: .statsChartCurrent), color: .accentColor)
        LegendItem(title: String(localized: .statsChartEarlier), color: Color(nsColor: .tertiaryLabelColor))

        if !curve.projection.isEmpty { LegendItem(title: String(localized: .statsChartProjection), color: .accentColor, dashed: true) }

        Spacer()

        if let runsOut = curve.runsOut { Text(.statsChartRunsOut(time: runsOut.formatted(.dateTime.weekday(.abbreviated).hour().minute()))).font(.caption).foregroundStyle(.secondary) }
      }
    }
    .accessibilityElement(children: .contain)
  }

  private func readout(_ hours: Double) -> some View {
    let earlierValues = earlier.compactMap { percent($0, at: hours) }
    let average = earlierValues.isEmpty ? nil : earlierValues.reduce(0, +) / Double(earlierValues.count)

    return VStack(alignment: .leading, spacing: 2) {
      Text(start.addingTimeInterval(hours * 3600).formatted(.dateTime.weekday(.abbreviated).hour()))
        .foregroundStyle(.secondary)

      if let value = current.flatMap({ percent($0, at: hours) }) { Text(.statsReadoutCurrent(percent: StatsTables.points(value))) }

      if let average { Text(.statsReadoutEarlier(percent: StatsTables.points(average))).foregroundStyle(.secondary) }
    }
    .font(.caption.monospacedDigit())
    .padding(6)
    .background(.background, in: RoundedRectangle(cornerRadius: 6))
    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
  }
}

/// Quota per working hour as stat tiles.
struct PerHourTiles: View {
  let tiles: [PerHourTile]

  private func title(_ tile: PerHourTile) -> String {
    let span = switch tile.span {
    case .today: String(localized: .statsPerHourToday)
    case .window: String(localized: .statsPerHourWindow)
    case .lastWindow: String(localized: .statsPerHourLastWindow)
    }

    guard let family = tile.family else { return span }

    return tile.ownLimit ? String(localized: .statsPerHourOwnLimit(model: String(localized: QuotaStyle.title(family)))) : "\(String(localized: QuotaStyle.title(family))), \(span)"
  }

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 16) {
      ForEach(tiles) { tile in
        VStack(alignment: .leading, spacing: 2) {
          Text(title(tile)).font(.caption).foregroundStyle(.secondary)
          Text(tile.value.map { String(localized: .statsPerHourValue(value: $0.formatted(.number.precision(.fractionLength(2))))) } ?? "–")
            .font(.title2.monospacedDigit())
            .textSelection(.enabled)
          Text(.statsPerHourDetail(points: StatsTables.points(tile.points), hours: StatsTables.format(tile.hours * 3600, .duration)))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
      }
    }
  }
}

/// Each weekly window as one bar: the percent used, then the unspent rest up to 100%, with a lock where the limit was reached.
struct WeeksChart: View {
  let weeks: [WeekWindow]

  var body: some View {
    Chart(weeks) { week in
      let label = week.isCurrent ? String(localized: .statsWeeksCurrent) : week.resets.formatted(.dateTime.month(.abbreviated).day())
      let used = min(week.finalPercent, 100)

      BarMark(x: .value(String(localized: .statsChartWindow), label), y: .value(String(localized: .statsAxisPercent), used))
        .foregroundStyle(Color.accentColor)
        .annotation(position: .top) {
          if week.lockoutHours > 0 { Label(StatsTables.format(week.lockoutHours * 3600, .duration), systemImage: "lock.fill").font(.caption2).foregroundStyle(.secondary) }
        }

      if !week.isCurrent {
        BarMark(x: .value(String(localized: .statsChartWindow), label), y: .value(String(localized: .statsAxisPercent), 100 - used))
          .foregroundStyle(.quaternary)
      }
    }
    .chartYScale(domain: 0...110)
    .chartYAxis { AxisMarks(values: [0, 50, 100]) { AxisGridLine(); AxisValueLabel(format: Decimal.FormatStyle.Percent.percent.scale(1)) } }
    .frame(height: 170)
  }
}

/// 5-hour windows on a calendar: a row per day, hours across, shaded by the percent each window reached; full windows carry a lock.
struct SessionStrip: View {
  let sessions: [SessionWindow]
  let days: [Date]

  private struct Piece: Identifiable {
    var id: String
    var day: String
    var start: Double
    var end: Double
    var percent: Double
    var full: Bool
  }

  private var pieces: [Piece] {
    let calendar = Calendar.current
    return sessions.flatMap { window -> [Piece] in
      var result: [Piece] = []
      var from = window.start

      while from < window.end {
        let dayStart = calendar.startOfDay(for: from)
        let next = min(window.end, calendar.date(byAdding: .day, value: 1, to: dayStart) ?? window.end)
        let piece = Piece(id: "\(window.end.timeIntervalSince1970).\(result.count)", day: label(dayStart), start: from.timeIntervalSince(dayStart) / 3600, end: next.timeIntervalSince(dayStart) / 3600, percent: window.finalPercent, full: window.finalPercent >= 100 && next == window.end)
        result.append(piece)
        from = next
      }

      return result
    }
  }

  private func label(_ day: Date) -> String { day.formatted(.dateTime.month(.abbreviated).day()) }

  var body: some View {
    Chart(pieces) { piece in
      RectangleMark(xStart: .value(String(localized: .statsAxisHour), piece.start), xEnd: .value(String(localized: .statsAxisHour), piece.end), y: .value(String(localized: .statsAxisDay), piece.day), height: .ratio(0.8))
        .foregroundStyle(by: .value(String(localized: .statsAxisPercent), piece.percent))
        .annotation(position: .overlay, alignment: .trailing) {
          if piece.full { Image(systemName: "lock.fill").font(.system(size: 7)).foregroundStyle(.white) }
        }
    }
    .chartForegroundStyleScale(range: Gradient(colors: [QuotaStyle.rampLow, QuotaStyle.rampHigh]))
    .chartXScale(domain: 0...24)
    .chartXAxis {
      AxisMarks(values: [0, 6, 12, 18, 24]) { value in
        AxisGridLine()
        AxisValueLabel { if let hour = value.as(Double.self), hour < 24 { Text(Calendar.current.date(bySettingHour: Int(hour), minute: 0, second: 0, of: .now)?.formatted(.dateTime.hour()) ?? "") } }
      }
    }
    .chartYScale(domain: days.map(label).reversed())
    .chartYAxis { AxisMarks(values: days.map(label).enumerated().filter { $0.offset % 7 == 0 }.map(\.element)) { AxisValueLabel() } }
    .chartLegend(position: .bottom, alignment: .leading)
    .frame(height: CGFloat(days.count) * 9 + 40)
  }
}

/// Points per day stacked by model, with a crosshair that reads each model's points on the hovered day.
struct PointsChart: View {
  let days: [DailyPoints]
  @State private var hovered: Date?

  private var families: [ModelFamily] { ModelFamily.allCases.filter { family in days.contains { ($0.points[family] ?? 0) > 0 } } }

  var body: some View {
    Chart {
      ForEach(days) { day in
        ForEach(families, id: \.self) { family in
          BarMark(x: .value(String(localized: .statsAxisDay), day.day, unit: .day), y: .value(String(localized: .statsColumnShare), day.points[family] ?? 0))
            .foregroundStyle(by: .value(String(localized: .statsBreakdownModels), String(localized: QuotaStyle.title(family))))
        }
      }

      if let hovered, let day = days.first(where: { Calendar.current.isDate($0.day, inSameDayAs: hovered) }) {
        RuleMark(x: .value(String(localized: .statsAxisDay), day.day, unit: .day))
          .foregroundStyle(.clear)
          .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
            DayReadout(day: day.day, rows: families.map { (String(localized: QuotaStyle.title($0)), QuotaStyle.color($0), day.points[$0] ?? 0) })
          }
      }
    }
    .chartForegroundStyleScale(domain: families.map { String(localized: QuotaStyle.title($0)) }, range: families.map(QuotaStyle.color))
    .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: Decimal.FormatStyle.Percent.percent.scale(1)) } }
    .chartXSelection(value: $hovered)
    .chartLegend(position: .top, alignment: .leading)
    .frame(height: 190)
  }
}

/// Waste points per day stacked by kind.
struct WasteChart: View {
  let days: [DailyWaste]
  @State private var hovered: Date?

  var body: some View {
    Chart {
      ForEach(days) { day in
        ForEach(WasteKind.allCases, id: \.self) { kind in
          BarMark(x: .value(String(localized: .statsAxisDay), day.day, unit: .day), y: .value(String(localized: .statsColumnShare), day.points[kind] ?? 0))
            .foregroundStyle(by: .value(String(localized: .statsPageWaste), String(localized: QuotaStyle.title(kind))))
        }
      }

      if let hovered, let day = days.first(where: { Calendar.current.isDate($0.day, inSameDayAs: hovered) }) {
        RuleMark(x: .value(String(localized: .statsAxisDay), day.day, unit: .day))
          .foregroundStyle(.clear)
          .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
            DayReadout(day: day.day, rows: WasteKind.allCases.map { (String(localized: QuotaStyle.title($0)), QuotaStyle.color($0), day.points[$0] ?? 0) })
          }
      }
    }
    .chartForegroundStyleScale(domain: WasteKind.allCases.map { String(localized: QuotaStyle.title($0)) }, range: WasteKind.allCases.map(QuotaStyle.color))
    .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: Decimal.FormatStyle.Percent.percent.scale(1)) } }
    .chartXSelection(value: $hovered)
    .chartLegend(position: .top, alignment: .leading)
    .frame(height: 190)
  }
}

/// A hovered day's values, one line per series with its swatch.
struct DayReadout: View {
  let day: Date
  let rows: [(String, Color, Double)]

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(day.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)

      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        HStack(spacing: 4) {
          Circle().fill(row.1).frame(width: 6, height: 6)
          Text(row.0)
          Spacer(minLength: 8)
          Text(StatsTables.points(row.2))
        }
      }
    }
    .font(.caption.monospacedDigit())
    .frame(width: 170)
    .padding(6)
    .background(.background, in: RoundedRectangle(cornerRadius: 6))
    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
  }
}

/// Each reading interval's rise against what the fitted rate predicts from this Mac's tokens; rises with no local tokens sit at zero.
struct RateChart: View {
  let intervals: [QuotaInterval]

  private var largest: Double { max(intervals.map { max($0.points, $0.predicted ?? 0) }.max() ?? 1, 1) }

  var body: some View {
    Chart {
      LineMark(x: .value(String(localized: .statsAxisPredicted), 0.0), y: .value(String(localized: .statsAxisActual), 0.0), series: .value("", "diagonal"))
        .foregroundStyle(.tertiary)
      LineMark(x: .value(String(localized: .statsAxisPredicted), largest), y: .value(String(localized: .statsAxisActual), largest), series: .value("", "diagonal"))
        .foregroundStyle(.tertiary)

      ForEach(intervals) { interval in
        PointMark(x: .value(String(localized: .statsAxisPredicted), interval.predicted ?? 0), y: .value(String(localized: .statsAxisActual), interval.points))
          .foregroundStyle(by: .value(String(localized: .statsChartSource), interval.isOffMac ? String(localized: .statsChartOffMac) : String(localized: .statsChartThisMac)))
          .symbol(by: .value(String(localized: .statsChartSource), interval.isOffMac ? String(localized: .statsChartOffMac) : String(localized: .statsChartThisMac)))
          .symbolSize(30)
      }
    }
    .chartForegroundStyleScale(domain: [String(localized: .statsChartThisMac), String(localized: .statsChartOffMac)], range: [QuotaStyle.slots[0], QuotaStyle.slots[1]])
    .chartXAxisLabel(String(localized: .statsAxisPredicted))
    .chartYAxisLabel(String(localized: .statsAxisActual))
    .chartLegend(position: .top, alignment: .leading)
    .frame(height: 220)
  }
}
