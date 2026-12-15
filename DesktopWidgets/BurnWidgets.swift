import StatsSnapshot
import SwiftUI
import WidgetKit
import WidgetViews

struct WeeklyBurnWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "WeeklyBurn", provider: SnapshotProvider()) { entry in
      BurnEntryView(entry: entry, curve: entry.snapshot?.weekly, title: WidgetStrings.weeklyTitle, shortTitle: WidgetStrings.weeklyShort, missing: WidgetStrings.unavailable)
    }
    .configurationDisplayName(WidgetStrings.weeklyTitle)
    .description(WidgetStrings.weeklyDescription)
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

struct FableBurnWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "FableBurn", provider: SnapshotProvider()) { entry in
      BurnEntryView(entry: entry, curve: entry.snapshot?.fable, title: WidgetStrings.fableTitle, shortTitle: WidgetStrings.fableTitle, missing: WidgetStrings.fableNone)
    }
    .configurationDisplayName(WidgetStrings.fableTitle)
    .description(WidgetStrings.fableDescription)
    .supportedFamilies([.systemMedium])
  }
}

struct SessionBurnWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "SessionBurn", provider: SnapshotProvider()) { entry in
      BurnEntryView(entry: entry, curve: entry.snapshot?.session, title: WidgetStrings.sessionTitle, shortTitle: WidgetStrings.sessionShort, missing: WidgetStrings.unavailable)
    }
    .configurationDisplayName(WidgetStrings.sessionTitle)
    .description(WidgetStrings.sessionDescription)
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

/// The curve when there is one; `missing` when the snapshot has no such limit, and Stats Unavailable before any snapshot.
private struct BurnEntryView: View {
  let entry: SnapshotEntry
  let curve: BurnCurve?
  let title: LocalizedStringResource
  let shortTitle: LocalizedStringResource
  let missing: LocalizedStringResource
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      if let curve {
        BurnView(curve: curve, title: family == .systemSmall ? shortTitle : title, isMedium: family != .systemSmall)
      } else {
        Label(String(localized: entry.snapshot == nil ? WidgetStrings.unavailable : missing), systemImage: "chart.xyaxis.line").font(.callout).foregroundStyle(.secondary)
      }
    }
    .containerBackground(.fill.tertiary, for: .widget)
    .widgetURL(URL(string: "theseus://stats"))
  }
}
