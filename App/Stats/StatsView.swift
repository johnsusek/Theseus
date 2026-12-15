import AppKit
import ClaudeWorkspace
import SwiftUI
import WidgetViews

/// The Stats window: a sidebar of pages, and the picked page's charts or its one table.
struct StatsView: View {
  let model: StatsModel
  let workspace: Workspace
  let openSession: (Session) -> Void
  @AppStorage("StatsPage") private var page: StatsPage = .overview
  @State private var selection = Set<String>()

  var body: some View {
    NavigationSplitView {
      List(selection: Binding(get: { page }, set: { if let picked = $0 { page = picked } })) {
        Section(String(localized: .statsSectionQuota)) {
          OutlineGroup(StatsPage.quotaCharts, children: \.children) { item in label(item) }
        }

        Section(String(localized: .statsPageSummary)) {
          ForEach(StatsPage.summary) { item in label(item) }
        }

        Section(String(localized: .statsSectionActivity)) {
          ForEach(StatsPage.activity) { item in label(item) }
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

  private func label(_ item: StatsPage) -> some View { Label(String(localized: item.title), systemImage: item.symbol).tag(item) }

  private var isLoading: Bool { model.report == nil || (page.isQuota && model.quota == nil) }

  /// The page's one table, nil on a chart page or while its data is missing.
  private var table: StatsTable? {
    if page == .pace { return StatsTables.pace(workspace.planUsage, now: .now) }

    if let group = page.group { return model.report.map { StatsTables.stats($0, group: group) } }

    if let kind = page.breakdown { return model.report?.breakdowns[model.period]?.first { $0.kind == kind && !$0.rows.isEmpty }.map(StatsTables.breakdown) }

    guard let quota = model.quota else { return nil }

    let period = quota.periods[model.period]

    switch page {
    case .weeks: return quota.weeks.isEmpty ? nil : StatsTables.weeks(quota.weeks)
    case .wasteKinds: return quota.rate.isReady ? StatsTables.waste(period?.waste ?? [:]) : nil
    case .rateValues: return StatsTables.rate(quota.rate, period: period)
    default: break
    }

    guard quota.rate.isReady, let period else { return nil }

    let title = { (id: String) in workspace.session(id)?.title }
    let shares: StatsTable? = switch page {
    case .spendingModels: StatsTables.shares("models", title: String(localized: .statsBreakdownModels), period.models) { String(localized: QuotaStyle.title(ModelFamily(rawValue: $0.name) ?? .other)) }
    case .spendingProjects: StatsTables.shares("projects", title: String(localized: .statsBreakdownProjects), period.projects)
    case .conversations: StatsTables.shares("conversations", title: String(localized: .statsConversations), period.conversations, name: { share in share.detail.flatMap(title) ?? URL(filePath: share.name).lastPathComponent }, opens: true)
    case .turns: StatsTables.turns(period.turns, title: title)
    case .spendingAgentTypes: StatsTables.shares("agentTypes", title: String(localized: .statsBreakdownAgentTypes), period.agentTypes)
    case .spendingSkills: StatsTables.shares("skills", title: String(localized: .statsBreakdownSkills), period.skills)
    default: nil
    }
    return shares?.lines.isEmpty == false ? shares : nil
  }

  @ViewBuilder private var detail: some View {
    Group {
      if page.isChart {
        List {
          charts

          if model.quota == nil { scanning }
        }
        .listStyle(.inset)
      } else if let table {
        tableView(table)
      } else if isLoading {
        scanning.frame(maxWidth: 360).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ChartPlaceholder(text: emptyText).frame(maxHeight: .infinity)
      }
    }
    .navigationTitle(String(localized: page.title))
  }

  /// Why a table page has nothing to list.
  private var emptyText: String {
    if page.needsRate, let quota = model.quota, let missing = rateMissing(quota.rate) { return missing }

    return String(localized: .statsEmptyReadings)
  }

  private func tableView(_ table: StatsTable) -> some View {
    // A table with history keeps its last column title for the sparklines.
    let values = table.hasHistory ? Array(table.columns.dropLast()) : table.columns
    let hasBars = table.lines.contains { $0.bar != nil }

    return Table(table.lines, selection: $selection) {
      TableColumn(table.title) { line in Text(line.name).help(line.help ?? "") }

      TableColumnForEach(values.indices, id: \.self) { index in
        TableColumn(values[index]) { line in Text(line.cells.indices.contains(index) ? line.cells[index] : "").monospacedDigit() }
          .alignment(.numeric)
      }

      if table.hasHistory {
        TableColumn(table.columns.last ?? "") { line in Sparkline(values: line.history ?? []).frame(height: 14).opacity(line.history == nil ? 0 : 1) }
          .width(ideal: 132)
      }

      if hasBars {
        TableColumn(String()) { line in Gauge(value: line.bar ?? 0) {}.gaugeStyle(.linearCapacity).labelsHidden() }
          .width(ideal: 132)
      }
    }
    .onCopyCommand {
      let lines = table.lines.filter { selection.contains($0.id) }.map(\.copyText)
      return lines.isEmpty ? [] : [NSItemProvider(object: lines.joined(separator: "\n") as NSString)]
    }
    .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { ids in
      guard let id = table.lines.first(where: { ids.contains($0.id) })?.session, let session = workspace.session(id) else { return }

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
        .listRowSeparator(.hidden)
    } header: {
      Text(title).font(.subheadline.bold())
    }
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
  }
}
