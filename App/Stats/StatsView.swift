import AppKit
import ClaudeWorkspace
import SwiftUI
import WidgetViews

/// The Stats page: the Pace table, the stat groups, then the breakdowns for the period picked in the toolbar.
struct StatsView: View {
  let model: StatsModel
  let workspace: Workspace
  @State private var selection = Set<String>()

  private static let valueWidth: CGFloat = 92
  private static let historyWidth: CGFloat = 132

  var body: some View {
    let tables = StatsTables.all(model.report, period: model.period, usage: workspace.planUsage)

    List(selection: $selection) {
      ForEach(tables) { table in
        Section {
          ForEach(table.lines) { line in row(line, table: table).tag(line.id) }
        } header: {
          header(table)
        }
      }

      if model.report == nil { scanning }
    }
    .listStyle(.inset(alternatesRowBackgrounds: true))
    .onCopyCommand {
      let lines = tables.flatMap(\.lines).filter { selection.contains($0.id) }.map(\.copyText)
      return lines.isEmpty ? [] : [NSItemProvider(object: lines.joined(separator: "\n") as NSString)]
    }
    .toolbar {
      ToolbarItem {
        Picker(String(localized: .statsPeriod), selection: Binding(get: { model.period }, set: { model.period = $0 })) {
          Text(.statsPeriodToday).tag(StatsPeriod.today)
          Text(.statsPeriodWeek).tag(StatsPeriod.week)
          Text(.statsPeriodMonth).tag(StatsPeriod.month)
        }
        .pickerStyle(.segmented)
        .help(String(localized: .statsPeriod))
      }

      ToolbarItem {
        Button { model.load() } label: { Label(String(localized: .menuViewerReloadPage), systemImage: "arrow.clockwise") }
          .help(String(localized: .menuViewerReloadPage))
      }
    }
    .frame(minWidth: 640, minHeight: 360)
  }

  private func header(_ table: StatsTable) -> some View {
    HStack(spacing: 8) {
      Text(table.title).frame(maxWidth: .infinity, alignment: .leading)

      ForEach(Array(table.columns.enumerated()), id: \.offset) { index, column in
        Text(column).frame(width: table.hasHistory && index == table.columns.count - 1 ? Self.historyWidth : Self.valueWidth, alignment: .trailing)
      }

      if table.id == StatsBreakdown.Kind.hours.rawValue { Spacer().frame(width: Self.historyWidth) }
    }
    .font(.subheadline.bold())
    .lineLimit(1)
  }

  private func row(_ line: StatsLine, table: StatsTable) -> some View {
    HStack(spacing: 8) {
      Text(line.name).frame(maxWidth: .infinity, alignment: .leading).help(line.help ?? "")

      ForEach(Array(line.cells.enumerated()), id: \.offset) { _, cell in
        Text(cell).monospacedDigit().frame(width: Self.valueWidth, alignment: .trailing)
      }

      if table.hasHistory {
        Sparkline(values: line.history ?? []).frame(width: Self.historyWidth - 12, height: 14).padding(.leading, 12).opacity(line.history == nil ? 0 : 1)
      }

      if let bar = line.bar {
        Capsule().fill(.quaternary).overlay(alignment: .leading) {
          GeometryReader { geometry in Capsule().fill(.tint).frame(width: geometry.size.width * bar) }
        }
        .frame(width: Self.historyWidth - 12, height: 6)
        .padding(.leading, 12)
      }
    }
    .lineLimit(1)
  }

  private var scanning: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let progress = model.progress {
        ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
          Text(.statsScanning)
        } currentValueLabel: {
          Text(.statsScanned(done: progress.done, total: progress.total)).monospacedDigit()
        }
      } else {
        ProgressView { Text(.statsScanning) }.progressViewStyle(.linear)
      }
    }
    .padding(.vertical, 8)
    .selectionDisabled()
  }
}
