import StatsSnapshot
import SwiftUI
import WidgetKit

// Qualified, because the tests compile this beside the transcript's own `Widget` type.
struct EfficiencyWidget: SwiftUI.Widget {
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

/// Four tiles in a 2 by 2 grid; the large size gives the sparklines more height and lists the commands asked about most.
struct EfficiencyView: View {
  let section: EfficiencySection
  let isLarge: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: isLarge ? 14 : 10) {
        GridRow {
          tile(.cacheHits)
          tile(.toolFailures)
        }
        GridRow {
          tile(.permissionPrompts)
          tile(.medianTurn)
        }
      }

      if isLarge {
        MostAskedList(commands: section.mostAsked)
        Spacer(minLength: 0)
      }
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private func tile(_ kind: EfficiencyTile.Kind) -> some View {
    if let tile = section.tiles.first(where: { $0.kind == kind }) {
      EfficiencyTileView(tile: tile, sparklineHeight: isLarge ? 56 : 16)
    } else {
      Color.clear
    }
  }
}

private struct EfficiencyTileView: View {
  let tile: EfficiencyTile
  let sparklineHeight: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(tile.kind.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      Text(tile.formattedValue).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1)
      Sparkline(values: tile.series).frame(height: sparklineHeight)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct MostAskedList: View {
  let commands: [AskedCommand]

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(.Widgets.widgetEfficiencyMostAsked).font(.caption).foregroundStyle(.secondary)

      if commands.isEmpty {
        Text(.Widgets.widgetEfficiencyNoneAsked).font(.callout).foregroundStyle(.tertiary)
      }

      ForEach(commands, id: \.command) { asked in
        HStack {
          Text(asked.command).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 8)
          Text(asked.count, format: .number).font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
      }
    }
  }
}

extension EfficiencyTile.Kind {
  var title: LocalizedStringResource {
    switch self {
    case .cacheHits: .Widgets.widgetEfficiencyCacheHits
    case .toolFailures: .Widgets.widgetEfficiencyToolFailures
    case .permissionPrompts: .Widgets.widgetEfficiencyPermissionPrompts
    case .medianTurn: .Widgets.widgetEfficiencyMedianTurn
    }
  }
}

extension EfficiencyTile {
  var formattedValue: String {
    guard let value else { return String(localized: .Widgets.widgetNoValue) }

    switch kind {
    case .cacheHits, .toolFailures:
      return value.formatted(.percent.precision(.fractionLength(0...1)))
    case .permissionPrompts:
      return Int(value).formatted()
    case .medianTurn:
      return Duration.seconds(value).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    }
  }
}

extension StatsSnapshot {
  /// What the gallery and the placeholder show before the agent has written anything.
  static let sample = StatsSnapshot(writtenAt: .now, efficiency: EfficiencySection(
    tiles: [
      EfficiencyTile(kind: .cacheHits, value: 0.962, series: [0.94, 0.95, 0.97, 0.96, 0.95, 0.97, 0.98, 0.96, 0.95, 0.97, 0.96, 0.98, 0.97, 0.96]),
      EfficiencyTile(kind: .toolFailures, value: 0.026, series: [0.03, 0.04, 0.02, 0.03, nil, 0.05, 0.03, 0.02, 0.03, 0.02, 0.04, 0.02, 0.03, 0.02]),
      EfficiencyTile(kind: .permissionPrompts, value: 41, series: [9, 4, 6, 2, 0, 5, 8, 7, 3, 6, 11, 4, 5, 5]),
      EfficiencyTile(kind: .medianTurn, value: 104, series: [88, 120, 95, 140, nil, 70, 110, 98, 130, 101, 90, 115, 108, 97])
    ],
    mostAsked: [AskedCommand(command: "git push", count: 12), AskedCommand(command: "rm -rf", count: 7), AskedCommand(command: "WebFetch", count: 5), AskedCommand(command: "npm publish", count: 2), AskedCommand(command: "gh pr", count: 1)]
  ))
}
