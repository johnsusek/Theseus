import Charts
import StatsSnapshot
import SwiftUI

/// A weekly limit's burn: the small size shows the chart under its title with the run-out time, the medium adds axes, the percent
/// used beside the current line's end and a pace bar.
package struct BurnView: View {
  let curve: BurnCurve
  let title: LocalizedStringResource
  let isMedium: Bool
  let now: Date

  package init(curve: BurnCurve, title: LocalizedStringResource, isMedium: Bool, now: Date) {
    self.curve = curve
    self.title = title
    self.isMedium = isMedium
    self.now = now
  }

  private var runsOut: String? { curve.runsOut?.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }

  package var body: some View {
    if isMedium {
      VStack(alignment: .leading, spacing: 8) {
        Text(title).font(.subheadline.weight(.semibold))
        BurnChart(curve: curve, runsOut: runsOut, showAxes: true)
        PaceBar(used: curve.percent / 100, elapsed: curve.current.map { now.timeIntervalSince($0.start) / BurnCurve.length } ?? 0, isOver: curve.runsOut != nil)
      }
    } else {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline)
        BurnChart(curve: curve, runsOut: runsOut, showAxes: false)

        if let runsOut { Text(.Widgets.widgetBurnFull(time: runsOut)).font(.caption.weight(.semibold)).foregroundStyle(.orange).lineLimit(1) }
      }
    }
  }
}

/// Earlier windows muted, the current one in the accent color ending in a dot, and the forecast dashed to 100% (orange, with a dot) or to the reset.
private struct BurnChart: View {
  let curve: BurnCurve
  let runsOut: String?
  let showAxes: Bool

  private var start: Date { (curve.current ?? curve.windows.last)?.start ?? .now }

  var body: some View {
    let hours = String(localized: .Widgets.widgetAxisHours)
    let percent = String(localized: .Widgets.widgetAxisPercent)
    let week = String(localized: .Widgets.widgetAxisWeek)

    Chart {
      RuleMark(y: .value(percent, 100)).foregroundStyle(.tertiary).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))

      ForEach(curve.windows) { window in
        ForEach(Array(window.points.enumerated()), id: \.offset) { _, point in
          LineMark(x: .value(hours, point.hours), y: .value(percent, point.percent), series: .value(week, window.resets.timeIntervalSince1970))
            .foregroundStyle(window.isCurrent ? Color.accentColor : Color(nsColor: .tertiaryLabelColor))
            .lineStyle(StrokeStyle(lineWidth: window.isCurrent ? 2 : 1.5))
            .interpolationMethod(.stepEnd)
        }
      }

      ForEach(Array(curve.projection.enumerated()), id: \.offset) { _, point in
        LineMark(x: .value(hours, point.hours), y: .value(percent, point.percent), series: .value(week, -1))
          .foregroundStyle(runsOut == nil ? Color.accentColor.opacity(0.5) : Color.orange)
          .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 4]))
      }

      if let latest = curve.current?.points.last {
        PointMark(x: .value(hours, latest.hours), y: .value(percent, latest.percent))
          .foregroundStyle(Color.accentColor)
          .symbolSize(30)
          .annotation(position: .topLeading, spacing: 2) {
            if showAxes { Text(latest.percent / 100, format: .percent.precision(.fractionLength(0))).font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(Color.accentColor) }
          }
      }

      if let runsOut, let end = curve.projection.last {
        PointMark(x: .value(hours, end.hours), y: .value(percent, end.percent))
          .foregroundStyle(Color.orange)
          .symbolSize(30)
          .annotation(position: .top, spacing: 2) {
            if showAxes { Text(runsOut).font(.caption2.weight(.semibold)).foregroundStyle(.orange) }
          }
      }
    }
    .chartXScale(domain: 0...BurnCurve.hours)
    .chartYScale(domain: 0...115)
    .chartXAxis {
      if showAxes {
        // One mark per day of the window, labeled with the weekday it starts.
        AxisMarks(values: Array(stride(from: 0.0, to: BurnCurve.hours, by: 24))) { value in
          AxisGridLine()
          AxisValueLabel { Text(start.addingTimeInterval((value.as(Double.self) ?? 0) * 3600).formatted(.dateTime.weekday(.abbreviated))) }
        }
      }
    }
    .chartYAxis {
      if showAxes { AxisMarks(values: [0, 50, 100]) { AxisValueLabel(format: Decimal.FormatStyle.Percent.percent.scale(1)) } }
    }
  }
}

/// The share used as a fill, with a tick at the share of the window that has passed.
private struct PaceBar: View {
  let used: Double
  let elapsed: Double
  let isOver: Bool

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(.quaternary)
        Capsule().fill(isOver ? Color.orange : Color.accentColor).frame(width: geometry.size.width * min(used, 1))
        Rectangle().fill(.primary).frame(width: 2, height: 10).offset(x: geometry.size.width * min(elapsed, 1) - 1)
      }
    }
    .frame(height: 6)
  }
}

extension StatsSnapshot {
  /// What the gallery and the placeholder show before the agent has written anything: 53 hours into a week, three earlier weeks, the
  /// weekly limit running out Thursday and Fable lasting to the reset.
  package static let sample: StatsSnapshot = {
    let start = Date.now.addingTimeInterval(-53 * 3600)

    func curve(_ limit: LimitID, finals: [Double], current: Double, end: BurnCurve.Point) -> BurnCurve {
      let windows = (finals + [current]).enumerated().map { index, final in
        let isCurrent = index == finals.count
        let hours = Array(stride(from: 0.0, through: isCurrent ? 53 : BurnCurve.hours, by: 3))
        // Nights spend almost nothing; days vary a little from week to week.
        let steps = hours.map { hour in Int(hour) % 24 < 9 ? 0.05 : 1 + Double((index * 7 + Int(hour)) % 5) * 0.4 }
        let total = steps.reduce(0, +)
        var percent = 0.0
        let points = zip(hours, steps).map { hour, step in
          percent += step / total * final
          return BurnCurve.Point(hours: hour, percent: percent)
        }
        let resets = start.addingTimeInterval(Double(index - finals.count) * BurnCurve.length + BurnCurve.length)
        return BurnCurve.Window(resets: resets, points: points, isCurrent: isCurrent)
      }

      return BurnCurve(limit: limit, windows: windows, projection: [BurnCurve.Point(hours: 53, percent: current), end], runsOut: end.percent >= 100 ? start.addingTimeInterval(end.hours * 3600) : nil)
    }

    return StatsSnapshot(
      writtenAt: .now,
      weekly: curve(.weekly, finals: [88, 100, 74], current: 74, end: BurnCurve.Point(hours: 125, percent: 100)),
      fable: curve(LimitID(kind: "weekly_scoped", scope: "Fable"), finals: [52, 61, 40], current: 30, end: BurnCurve.Point(hours: 168, percent: 59))
    )
  }()
}
