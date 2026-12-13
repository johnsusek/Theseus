import AppKit
import ClaudeWorkspace
import SwiftUI
import WidgetViews

/// The Stats window: a sidebar of Quota and Activity pages, and the picked page as one list of charts and tables.
struct StatsView: View {
  let model: StatsModel
  let workspace: Workspace
  let openSession: (Session) -> Void
  @AppStorage("StatsPage") private var page: StatsPage = .overview
  @State private var selection = Set<String>()

  private static let valueWidth: CGFloat = 92
  private static let historyWidth: CGFloat = 132

  var body: some View {
    NavigationSplitView {
      List(selection: Binding(get: { page }, set: { if let picked = $0 { page = picked } })) {
        Section(String(localized: .statsSectionQuota)) {
          ForEach(StatsPage.allCases.filter(\.isQuota)) { item in Label(String(localized: item.title), systemImage: item.symbol).tag(item) }
        }

        Section(String(localized: .statsSectionActivity)) {
          ForEach(StatsPage.allCases.filter { !$0.isQuota }) { item in Label(String(localized: item.title), systemImage: item.symbol).tag(item) }
        }
      }
      .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 260)
    } detail: {
      detail
    }
    .toolbar {
      if page.usesPeriod {
        ToolbarItem {
          Picker(String(localized: .statsPeriod), selection: Binding(get: { model.period }, set: { model.period = $0 })) {
            Text(.statsPeriodToday).tag(StatsPeriod.today)
            Text(.statsPeriodWeek).tag(StatsPeriod.week)
            Text(.statsPeriodMonth).tag(StatsPeriod.month)
          }
          .pickerStyle(.segmented)
          .help(String(localized: .statsPeriod))
        }
      }

      ToolbarItem {
        Button { model.load() } label: { Label(String(localized: .menuViewerReloadPage), systemImage: "arrow.clockwise") }
          .help(String(localized: .menuViewerReloadPage))
      }
    }
    .onChange(of: page) { selection = [] }
    .frame(minWidth: 760, minHeight: 480)
  }

  private var tables: [StatsTable] {
    guard let report = model.report else { return page == .overview ? [StatsTables.pace(workspace.planUsage, now: .now)] : [] }

    guard page.isQuota else { return StatsTables.activity(page, report: report, period: model.period) }

    guard let quota = model.quota else { return [] }

    let period = quota.periods[model.period]
    let title = { (id: String) in workspace.session(id)?.title }

    switch page {
    case .overview: return [StatsTables.pace(workspace.planUsage, now: .now)]
    case .windows: return quota.weeks.isEmpty ? [] : [StatsTables.weeks(quota.weeks)]
    case .waste: return quota.rate.isReady ? [StatsTables.waste(period?.waste ?? [:])] : []
    case .rate: return [StatsTables.rate(quota.rate, period: period)]
    case .spending:
      guard quota.rate.isReady, let period else { return [] }

      return [
        StatsTables.shares("models", title: String(localized: .statsBreakdownModels), period.models) { String(localized: QuotaStyle.title(ModelFamily(rawValue: $0.name) ?? .other)) },
        StatsTables.shares("projects", title: String(localized: .statsBreakdownProjects), period.projects),
        StatsTables.shares("conversations", title: String(localized: .statsConversations), period.conversations, name: { share in share.detail.flatMap(title) ?? URL(filePath: share.name).lastPathComponent }, opens: true),
        StatsTables.turns(period.turns, title: title),
        StatsTables.shares("agentTypes", title: String(localized: .statsBreakdownAgentTypes), period.agentTypes),
        StatsTables.shares("skills", title: String(localized: .statsBreakdownSkills), period.skills)
      ].filter { !$0.lines.isEmpty }
    default: return []
    }
  }

  private var detail: some View {
    let tables = tables

    return List(selection: $selection) {
      if page == .overview { tableSections(tables) }

      if page.isQuota { charts }

      if page != .overview { tableSections(tables) }

      if model.report == nil || (page.isQuota && model.quota == nil) { scanning }
    }
    .listStyle(.inset(alternatesRowBackgrounds: true))
    .navigationTitle(String(localized: page.title))
    .onCopyCommand {
      let lines = tables.flatMap(\.lines).filter { selection.contains($0.id) }.map(\.copyText)
      return lines.isEmpty ? [] : [NSItemProvider(object: lines.joined(separator: "\n") as NSString)]
    }
    .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
      guard let id = tables.flatMap(\.lines).first(where: { ids.contains($0.id) })?.session, let session = workspace.session(id) else { return }

      openSession(session)
    }
  }

  @ViewBuilder private var charts: some View {
    if let quota = model.quota {
      let rateMissing = rateMissing(quota.rate)

      switch page {
      case .overview:
        chartSection(String(localized: .statsChartBurn)) {
          if quota.burn.allSatisfy(\.windows.isEmpty) {
            ChartPlaceholder(text: String(localized: .statsEmptyReadings))
          } else {
            VStack(spacing: 18) { ForEach(quota.burn.filter { !$0.windows.isEmpty }) { BurnChart(curve: $0) } }
          }
        }

        chartSection(String(localized: .statsPerHourTitle)) { PerHourTiles(tiles: quota.perHour) }
      case .windows:
        chartSection(String(localized: .statsChartWeeks)) {
          if quota.weeks.isEmpty { ChartPlaceholder(text: String(localized: .statsEmptyReadings)) } else { WeeksChart(weeks: quota.weeks) }
        }

        chartSection(String(localized: .statsChartSessions)) {
          if quota.sessions.isEmpty { ChartPlaceholder(text: String(localized: .statsEmptyReadings)) } else { SessionStrip(sessions: quota.sessions, days: quota.days) }
        }
      case .spending:
        chartSection(String(localized: .statsChartSpending)) {
          if let rateMissing { ChartPlaceholder(text: rateMissing) } else { PointsChart(days: quota.dailyPoints) }
        }
      case .waste:
        chartSection(String(localized: .statsPageWaste)) {
          if let rateMissing { ChartPlaceholder(text: rateMissing) } else { WasteChart(days: quota.dailyWaste) }
        }
      case .rate:
        chartSection(String(localized: .statsChartRate)) {
          if quota.intervals.isEmpty { ChartPlaceholder(text: String(localized: .statsEmptyReadings)) } else { RateChart(intervals: quota.intervals) }
        }
      default:
        EmptyView()
      }
    }
  }

  /// Why the pages that price tokens in points have nothing yet, or nil once the rate is ready.
  private func rateMissing(_ rate: ExchangeRate) -> String? {
    if rate.isReady { return nil }

    if rate.intervals < ExchangeRate.requiredIntervals { return String(localized: .statsEmptyRate(count: rate.intervals, required: ExchangeRate.requiredIntervals)) }

    return String(localized: .statsEmptyFit(fit: (rate.fit ?? 0).formatted(.number.precision(.fractionLength(2)))))
  }

  private func chartSection(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    Section {
      content()
        .padding(.vertical, 8)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .selectionDisabled()
    } header: {
      Text(title).font(.subheadline.bold())
    }
  }

  private func tableSections(_ tables: [StatsTable]) -> some View {
    ForEach(tables) { table in
      Section {
        ForEach(table.lines) { line in row(line, table: table).tag(line.id) }
      } header: {
        header(table)
      }
    }
  }

  private func header(_ table: StatsTable) -> some View {
    HStack(spacing: 8) {
      Text(table.title).frame(maxWidth: .infinity, alignment: .leading)

      ForEach(Array(table.columns.enumerated()), id: \.offset) { index, column in
        Text(column).frame(width: table.hasHistory && index == table.columns.count - 1 ? Self.historyWidth : Self.valueWidth, alignment: .trailing)
      }

      if table.lines.contains(where: { $0.bar != nil }) { Spacer().frame(width: Self.historyWidth) }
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

      if table.lines.contains(where: { $0.bar != nil }) {
        Capsule().fill(.quaternary).overlay(alignment: .leading) {
          GeometryReader { geometry in Capsule().fill(.tint).frame(width: geometry.size.width * (line.bar ?? 0)) }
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
