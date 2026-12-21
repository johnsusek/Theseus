import Charts
import StatsSnapshot
import SwiftUI

/// A burn widget while its limit is used up and credits pay: the credits left since the limit filled, counting down, with the
/// forecast to the limit's reset. The medium size adds axes and the credits left beside the title.
struct CreditsView: View {
  let burn: CreditsBurn
  let title: LocalizedStringResource
  let isMedium: Bool

  private var runsOut: String? { burn.runsOut?.formatted(burn.hours > 24 ? .dateTime.weekday(.abbreviated).hour().minute() : .dateTime.hour().minute()) }

  var body: some View {
    let left = Text(.Widgets.widgetCreditsLeft(credits: Int(burn.remaining))).monospacedDigit()

    if isMedium {
      VStack(alignment: .leading, spacing: 8) {
        // The run-out time sits here rather than at the forecast's end, where the line runs down into it.
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(title).font(.headline.weight(.semibold))
          Spacer()
          left.foregroundStyle(Color.accentColor)

          if let runsOut { Text(runsOut).foregroundStyle(.orange) }
        }
        .font(.subheadline.weight(.semibold))

        CreditsChart(burn: burn, runsOut: runsOut, showAxes: true)
      }
    } else {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline.bold())
        CreditsChart(burn: burn, runsOut: runsOut, showAxes: false)
        left.font(.caption.weight(.semibold)).foregroundStyle(runsOut == nil ? Color.accentColor : .orange).lineLimit(1)
      }
    }
  }
}

/// Credits left as a step line in the accent color ending in a dot, and the forecast dashed to zero (orange, with the run-out time)
/// or to the reset. The y axis runs from the credits left at the fill down to the forecast's end, so a small spend against a large
/// cap still shows a slope.
private struct CreditsChart: View {
  let burn: CreditsBurn
  let runsOut: String?
  let showAxes: Bool

  private var domain: ClosedRange<Double> {
    let top = (burn.points + burn.projection).map(\.credits).max() ?? 1
    let bottom = runsOut == nil ? burn.atReset * 0.9 : 0
    return bottom...max(top, bottom + 1)
  }

  /// Hours from the fill to each local midnight (more than a day to the reset) or top of the hour inside it.
  private var marks: [Double] {
    let calendar = Calendar.current
    let unit: Calendar.Component = burn.hours > 24 ? .day : .hour
    guard let first = calendar.dateInterval(of: unit, for: burn.filledAt)?.end else { return [] }

    var dates: [Date] = []
    var date = first

    while date < burn.resets {
      dates.append(date)
      guard let next = calendar.date(byAdding: unit, value: unit == .hour && burn.hours > 6 ? 2 : 1, to: date) else { break }
      date = next
    }

    return dates.map { $0.timeIntervalSince(burn.filledAt) / 3600 }
  }

  var body: some View {
    let hours = String(localized: .Widgets.widgetAxisHours)
    let credits = String(localized: .Widgets.widgetAxisCredits)
    let series = String(localized: .Widgets.widgetAxisWindow)
    let forecast = runsOut == nil ? Color.accentColor.opacity(0.5) : Color.orange

    Chart {
      if runsOut != nil { RuleMark(y: .value(credits, 0)).foregroundStyle(.tertiary).lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3])) }

      ForEach(Array(burn.points.enumerated()), id: \.offset) { _, point in
        LineMark(x: .value(hours, point.hours), y: .value(credits, point.credits), series: .value(series, 0))
          .foregroundStyle(Color.accentColor)
          .lineStyle(StrokeStyle(lineWidth: 2))
          .interpolationMethod(.stepEnd)
      }

      ForEach(Array(burn.projection.enumerated()), id: \.offset) { _, point in
        LineMark(x: .value(hours, point.hours), y: .value(credits, point.credits), series: .value(series, -1))
          .foregroundStyle(forecast)
          .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 4]))
      }

      if let latest = burn.points.last {
        PointMark(x: .value(hours, latest.hours), y: .value(credits, latest.credits)).foregroundStyle(Color.accentColor).symbolSize(30)
      }

      // Where the forecast ends: an orange dot when the credits run out, else the credits expected at the reset.
      if let end = burn.projection.last {
        PointMark(x: .value(hours, end.hours), y: .value(credits, end.credits))
          .foregroundStyle(forecast)
          .symbolSize(runsOut == nil ? 0 : 30)
          .annotation(position: .top, alignment: .trailing, spacing: 2) {
            if showAxes && runsOut == nil { Text(Int(end.credits), format: .number).font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(Color.accentColor.opacity(0.7)) }
          }
      }
    }
    .chartXScale(domain: 0...max(burn.hours, 0.1))
    .chartYScale(domain: domain)
    .chartXAxis {
      if showAxes {
        AxisMarks(values: marks) { value in
          AxisGridLine()
          AxisValueLabel { Text(burn.filledAt.addingTimeInterval((value.as(Double.self) ?? 0) * 3600).formatted(burn.hours > 24 ? .dateTime.weekday(.abbreviated) : .dateTime.hour())) }
        }
      }
    }
    .chartYAxis {
      if showAxes { AxisMarks(values: .automatic(desiredCount: 3)) }
    }
  }
}
