import StatsSnapshot
import SwiftUI
import WidgetKit
import WidgetViews

struct LargeContextsWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "LargeContexts", provider: SnapshotProvider()) { entry in
      LargeContextsEntryView(entry: entry)
    }
    .configurationDisplayName(WidgetStrings.largeContextsTitle)
    .description(WidgetStrings.largeContextsDescription)
    .supportedFamilies([.systemMedium, .systemLarge])
  }
}

/// The list when there is a snapshot, and Stats Unavailable before any.
private struct LargeContextsEntryView: View {
  let entry: SnapshotEntry
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      if let snapshot = entry.snapshot {
        LargeContextsView(contexts: snapshot.largeContexts, rows: family == .systemLarge ? 7 : 3)
      } else {
        Label(String(localized: WidgetStrings.unavailable), systemImage: "text.word.spacing").font(.callout).foregroundStyle(.secondary)
      }
    }
    .containerBackground(.fill.tertiary, for: .widget)
  }
}
