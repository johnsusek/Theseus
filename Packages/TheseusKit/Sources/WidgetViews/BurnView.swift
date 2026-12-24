import Charts
import StatsSnapshot
import SwiftUI

/// A limit's burn: the small size shows the chart under its title with the run-out time, the medium adds axes, the percent
/// used beside the current line's end and the forecast's value at its end.
public struct BurnView: View {
  let curve: BurnCurve
  let title: LocalizedStringResource
  let isMedium: Bool

  /// A view of `curve` under `title`, at the medium size when `isMedium` and the small size otherwise.
  public init(curve: BurnCurve, title: LocalizedStringResource, isMedium: Bool) {
    self.curve = curve
    self.title = title
    self.isMedium = isMedium
  }

  private var runsOut: String? { curve.runsOut?.formatted(curve.isWeekly ? .dateTime.weekday(.abbreviated).hour().minute() : .dateTime.hour().minute()) }

  public var body: some View {
    if let credits = curve.credits {
      CreditsView(burn: credits, title: title, isMedium: isMedium)
    } else if isMedium {
      VStack(alignment: .leading, spacing: 8) {
        Text(title).font(.headline.weight(.semibold))
        BurnChart(curve: curve, runsOut: runsOut, showAxes: true)
      }
    } else {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline.bold())
        BurnChart(curve: curve, runsOut: runsOut, showAxes: false)

        if let runsOut { Text(.Widgets.widgetBurnFull(time: runsOut)).font(.caption.weight(.semibold)).foregroundStyle(.orange).lineLimit(1) }
      }
    }
  }
}

/// Earlier windows muted, the current one in the accent color ending in a dot, the forecast dashed to 100% (orange, with a dot) or to
/// the reset, and the earlier weeks' range shaded behind it.
private struct BurnChart: View {
  let curve: BurnCurve
  let runsOut: String?
  let showAxes: Bool

  private var start: Date { (curve.current ?? curve.windows.last)?.start ?? .now }

  /// Hours from the window's start to each local midnight (weekly) or top of the hour (session) inside it.
  private var marks: [Double] {
    let calendar = Calendar.current
    let unit: Calendar.Component = curve.isWeekly ? .day : .hour
    guard let first = calendar.dateInterval(of: unit, for: start)?.end else { return [] }

    var dates: [Date] = []
    var date = first

    while date.timeIntervalSince(start) < curve.hours * 3600 {
      dates.append(date)
      guard let next = calendar.date(byAdding: unit, value: 1, to: date) else { break }
      date = next
    }

    return dates.map { $0.timeIntervalSince(start) / 3600 }
  }

  /// The forecast ends within a label's width and height of the current line's end, so its label above the dot would cover the
  /// percent used. A quarter of the chart's width and 16 points of percent are a run-out time's size at the medium widget's scale.
  private var endsBesideLatest: Bool {
    guard let latest = curve.current?.points.last, let end = curve.projection.last else { return false }

    return (end.hours - latest.hours) / curve.hours < 0.25 && abs(end.percent - latest.percent) < 16
  }

  var body: some View {
    let hours = String(localized: .Widgets.widgetAxisHours)
    let percent = String(localized: .Widgets.widgetAxisPercent)
    let series = String(localized: .Widgets.widgetAxisWindow)

    Chart {
      RuleMark(y: .value(percent, 100)).foregroundStyle(.tertiary).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))

      ForEach(Array(curve.band.enumerated()), id: \.offset) { _, range in
        AreaMark(x: .value(hours, range.hours), yStart: .value(percent, range.low), yEnd: .value(percent, range.high))
          .foregroundStyle((runsOut == nil ? Color.accentColor : Color.orange).opacity(0.15))
      }

      ForEach(curve.windows) { window in
        ForEach(Array(window.points.enumerated()), id: \.offset) { _, point in
          LineMark(x: .value(hours, point.hours), y: .value(percent, point.percent), series: .value(series, window.resets.timeIntervalSince1970))
            .foregroundStyle(window.isCurrent ? Color.accentColor : Color(nsColor: .tertiaryLabelColor))
            .lineStyle(StrokeStyle(lineWidth: window.isCurrent ? 2 : 1.5))
            .interpolationMethod(.stepEnd)
        }
      }

      ForEach(Array(curve.projection.enumerated()), id: \.offset) { _, point in
        LineMark(x: .value(hours, point.hours), y: .value(percent, point.percent), series: .value(series, -1))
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

      // Where the forecast ends: an orange dot with the run-out time, or the percent expected at the reset.
      if let end = curve.projection.last {
        PointMark(x: .value(hours, end.hours), y: .value(percent, end.percent))
          .foregroundStyle(runsOut == nil ? Color.accentColor.opacity(0.5) : Color.orange)
          .symbolSize(runsOut == nil ? 0 : 30)
          .annotation(position: endsBesideLatest ? .bottomTrailing : .top, alignment: .trailing, spacing: 2) {
            if showAxes {
              Group {
                if let runsOut {
                  Text(runsOut).foregroundStyle(.orange)
                } else {
                  Text(end.percent / 100, format: .percent.precision(.fractionLength(0))).foregroundStyle(Color.accentColor.opacity(0.7))
                }
              }
              .font(.caption2.weight(.semibold).monospacedDigit())
            }
          }
      }
    }
    .chartXScale(domain: 0...curve.hours)
    .chartYScale(domain: 0...115)
    .chartXAxis {
      if showAxes {
        // A mark at each local midnight of a week, labeled with its weekday, or at each clock hour of a session.
        AxisMarks(values: marks) { value in
          AxisGridLine()
          AxisValueLabel { Text(start.addingTimeInterval((value.as(Double.self) ?? 0) * 3600).formatted(curve.isWeekly ? .dateTime.weekday(.abbreviated) : .dateTime.hour())) }
        }
      }
    }
    .chartYAxis {
      if showAxes { AxisMarks(values: [0, 50, 100]) { AxisValueLabel(format: Decimal.FormatStyle.Percent.percent.scale(1)) } }
    }
  }
}

extension BurnCurve {
  var isWeekly: Bool { length > 86400 }

  /// The sample weekly curve after it filled 26 hours ago: 500 credits then, spent in bursts, forecast to run out before the reset.
  package static var creditsSample: BurnCurve {
    var curve = StatsSnapshot.sample.weekly ?? BurnCurve(limit: .weekly, length: 7 * 86400, windows: [], projection: [], runsOut: nil, band: [])
    let filledAt = Date.now.addingTimeInterval(-26 * 3600)
    let spent = [0.0, 0, 12, 30, 31, 31, 58, 80, 96, 96, 120, 151, 170, 170]
    let points = spent.enumerated().map { index, spent in CreditsBurn.Point(hours: Double(index) * 2, credits: 500 - spent) }
    let rate = 151.0 / 24
    curve.credits = CreditsBurn(filledAt: filledAt, resets: filledAt.addingTimeInterval(80 * 3600), points: points, projection: [CreditsBurn.Point(hours: 26, credits: 330), CreditsBurn.Point(hours: 26 + 330 / rate, credits: 0)], runsOut: filledAt.addingTimeInterval((26 + 330 / rate) * 3600))
    return curve
  }
}

extension StatsSnapshot {
  /// What the gallery and the placeholder show before the agent has written anything: 53 hours into a week with three earlier weeks,
  /// the weekly limit running out Thursday and Fable lasting to the reset; 3 hours into a session that runs out before its reset; and
  /// four large contexts.
  public static let sample: StatsSnapshot = {
    func curve(_ limit: LimitID, length: TimeInterval, elapsed: Double, finals: [Double], current: Double, end: BurnCurve.Point) -> BurnCurve {
      let start = Date.now.addingTimeInterval(-elapsed * 3600)
      let hours = length / 3600
      let windows = (finals + [current]).enumerated().map { index, final in
        let isCurrent = index == finals.count
        let marks = Array(stride(from: 0.0, through: isCurrent ? elapsed : hours, by: hours / 56))
        // Nights spend almost nothing; days vary a little from window to window.
        let steps = marks.map { hour in length > 86400 && Int(hour) % 24 < 9 ? 0.05 : 1 + Double((index * 7 + Int(hour * 10)) % 5) * 0.4 }
        let total = steps.reduce(0, +)
        var percent = 0.0
        let points = zip(marks, steps).map { hour, step in
          percent += step / total * final
          return BurnCurve.Point(hours: hour, percent: percent)
        }
        let windowStart = start.addingTimeInterval(Double(index - finals.count) * length)
        return BurnCurve.Window(start: windowStart, resets: windowStart.addingTimeInterval(length), points: points, isCurrent: isCurrent)
      }

      // A week's band spreads to 12 points either side of the forecast by the reset.
      let band = length > 86400 ? [BurnCurve.Range(hours: elapsed, low: current, high: current), BurnCurve.Range(hours: hours, low: min(end.percent, 100) - 12, high: min(end.percent + 12, 100))] : []
      return BurnCurve(limit: limit, length: length, windows: windows, projection: [BurnCurve.Point(hours: elapsed, percent: current), end], runsOut: end.percent >= 100 ? start.addingTimeInterval(end.hours * 3600) : nil, band: band)
    }

    let week: TimeInterval = 7 * 86400
    return StatsSnapshot(
      writtenAt: .now,
      weekly: curve(.weekly, length: week, elapsed: 53, finals: [88, 100, 74], current: 74, end: BurnCurve.Point(hours: 125, percent: 100)),
      fable: curve(LimitID(kind: "weekly_scoped", scope: "Fable"), length: week, elapsed: 53, finals: [52, 61, 40], current: 30, end: BurnCurve.Point(hours: 168, percent: 59)),
      session: curve(.session, length: 5 * 3600, elapsed: 3, finals: [64, 100, 41, 82], current: 70, end: BurnCurve.Point(hours: 4.3, percent: 100)),
      largeContexts: [
        LargeContext(id: "sample-1", title: "Add a 5-hour burn widget", project: "Theseus", peak: 412_000, lastReply: .now.addingTimeInterval(-600)),
        LargeContext(id: "sample-2", title: "Port the markdown renderer to TextKit 2 and keep table layout", project: "Theseus", peak: 318_500, lastReply: .now.addingTimeInterval(-7200)),
        LargeContext(id: "sample-3", title: "Release pipeline", project: "claude-code-tracker", peak: 236_000, lastReply: .now.addingTimeInterval(-86400)),
        LargeContext(id: "sample-4", title: "Grid cell tests", project: "FolderKit", peak: 204_100, lastReply: .now.addingTimeInterval(-3 * 86400))
      ]
    )
  }()
}
