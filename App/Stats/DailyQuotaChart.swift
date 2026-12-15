import Charts
import SwiftUI

/// Daily points stacked by series, with the hovered day's values under the chart.
struct DailyQuotaChart: View {
  struct Series {
    let title: String
    let color: Color
  }

  struct Day: Identifiable {
    let date: Date
    /// One value per series, in legend order.
    let points: [Double]
    var id: Date { date }
  }

  let days: [Day]
  let series: [Series]
  let seriesTitle: String
  @State private var hovered: Date?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      chart
      readout
    }
  }

  private var chart: some View {
    Chart {
      ForEach(days) { day in
        ForEach(series.indices, id: \.self) { index in
          BarMark(x: .value(String(localized: .statsAxisDay), day.date, unit: .day), y: .value(String(localized: .statsColumnShare), day.points[index]))
            .foregroundStyle(by: .value(seriesTitle, series[index].title))
        }
      }
    }
    .chartForegroundStyleScale(domain: series.map(\.title), range: series.map(\.color))
    .chartYAxis {
      AxisMarks {
        AxisGridLine()
        AxisValueLabel(format: Decimal.FormatStyle.Percent.percent.scale(1))
      }
    }
    .chartXSelection(value: $hovered)
    .chartLegend(position: .top, alignment: .leading)
    .frame(height: 190)
  }

  /// A space keeps the line's height while no day is hovered.
  private var readout: some View {
    HStack(spacing: 12) {
      if let hovered, let day = days.first(where: { Calendar.current.isDate($0.date, inSameDayAs: hovered) }) {
        Text(day.date.formatted(date: .abbreviated, time: .omitted))

        ForEach(series.indices, id: \.self) { index in
          HStack(spacing: 4) {
            Text(series[index].title)
            Text(StatsTables.points(day.points[index])).foregroundStyle(.primary)
          }
        }
      } else {
        Text(verbatim: " ")
      }
    }
    .font(.caption.monospacedDigit())
    .foregroundStyle(.secondary)
  }
}
