import Foundation

/// The Stats window's sidebar items, in order.
enum StatsPage: String, CaseIterable, Identifiable {
  case overview, windows, spending, waste, rate
  case summary, projects, models, tools, hours

  var id: Self { self }
  var isQuota: Bool { [.overview, .windows, .spending, .waste, .rate].contains(self) }
  /// Pages drawn per plan window ignore the toolbar's period.
  var usesPeriod: Bool { ![.overview, .windows].contains(self) }

  var title: LocalizedStringResource {
    switch self {
    case .overview: .statsPageOverview
    case .windows: .statsPageWindows
    case .spending: .statsPageSpending
    case .waste: .statsPageWaste
    case .rate: .statsPageRate
    case .summary: .statsPageSummary
    case .projects: .statsBreakdownProjects
    case .models: .statsBreakdownModels
    case .tools: .statsBreakdownTools
    case .hours: .statsBreakdownHours
    }
  }

  var symbol: String {
    switch self {
    case .overview: "gauge.with.dots.needle.50percent"
    case .windows: "calendar"
    case .spending: "chart.pie"
    case .waste: "arrow.3.trianglepath"
    case .rate: "arrow.left.arrow.right"
    case .summary: "list.bullet.rectangle"
    case .projects: "folder"
    case .models: "cpu"
    case .tools: "hammer"
    case .hours: "clock"
    }
  }
}
