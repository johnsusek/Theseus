import StatsSnapshot
import SwiftUI
import WidgetKit
import WidgetViews

struct EfficiencyWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WidgetKind.efficiency.rawValue, provider: SnapshotProvider(kind: .efficiency)) { entry in
      Group {
        if let section = entry.snapshot?.efficiency {
          EfficiencyEntryView(section: section)
        } else {
          Label(String(localized: .Widgets.widgetUnavailable), systemImage: "chart.bar.xaxis").font(.callout).foregroundStyle(.secondary)
        }
      }
      .containerBackground(.fill.tertiary, for: .widget)
      .widgetURL(URL(string: "theseus://stats"))
    }
    .configurationDisplayName(LocalizedStringResource.Widgets.widgetEfficiencyTitle)
    .description(LocalizedStringResource.Widgets.widgetEfficiencyDescription)
    .supportedFamilies([.systemMedium, .systemLarge])
  }
}

private struct EfficiencyEntryView: View {
  let section: EfficiencySection
  @Environment(\.widgetFamily) private var family

  var body: some View { EfficiencyView(section: section, isLarge: family == .systemLarge) }
}
