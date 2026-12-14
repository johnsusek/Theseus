import Charts
import SwiftUI

/// Daily points stacked by series, with a readout for the hovered day.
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
    Chart {
      ForEach(days) { day in
        ForEach(series.indices, id: \.self) { index in
          BarMark(x: .value(String(localized: .statsAxisDay), day.date, unit: .day), y: .value(String(localized: .statsColumnShare), day.points[index]))
            .foregroundStyle(by: .value(seriesTitle, series[index].title))
        }
      }

      if let hovered, let day = days.first(where: { Calendar.current.isDate($0.date, inSameDayAs: hovered) }) {
        RuleMark(x: .value(String(localized: .statsAxisDay), day.date, unit: .day))
          .foregroundStyle(.clear)
          .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
            readout(day)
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

  private func readout(_ day: Day) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(day.date.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)

      ForEach(series.indices, id: \.self) { index in
        HStack(spacing: 4) {
          Circle().fill(series[index].color).frame(width: 6, height: 6)
          Text(series[index].title)
          Spacer(minLength: 8)
          Text(StatsTables.points(day.points[index]))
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
