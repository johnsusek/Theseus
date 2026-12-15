import ClaudeWorkspace
import Foundation

/// A Stats window page: a quota page of charts, with its tables listed under it in the sidebar, or one table.
enum StatsPage: String, CaseIterable, Identifiable {
  case overview, pace, windows, weeks, spending, spendingModels, spendingProjects, conversations, turns, spendingAgentTypes, spendingSkills
  case waste, wasteKinds, rate, rateValues
  case output, habits, efficiency, other
  case projects, apps, models, efforts, tools, mcpServers, skills, agentTypes, askedCommands, hours

  static let quotaCharts: [StatsPage] = [.overview, .windows, .spending, .waste, .rate]
  static let summary: [StatsPage] = [.output, .habits, .efficiency, .other]
  static let activity: [StatsPage] = [.projects, .apps, .models, .efforts, .tools, .mcpServers, .skills, .agentTypes, .askedCommands, .hours]

  var id: Self { self }
  var isChart: Bool { Self.quotaCharts.contains(self) }
  var isQuota: Bool { Self.quotaCharts.contains { $0 == self || $0.children?.contains(self) == true } }
  /// Tables priced in points, which wait for the exchange rate.
  var needsRate: Bool { self == .wasteKinds || Self.spending.children?.contains(self) == true }
  /// Pages drawn per plan window, and the summary tables that list every period, ignore the toolbar's period.
  var usesPeriod: Bool { ![.overview, .pace, .windows, .weeks].contains(self) && group == nil }
  var breakdown: StatsBreakdown.Kind? { StatsBreakdown.Kind(rawValue: rawValue) }

  /// A chart page's tables.
  var children: [StatsPage]? {
    switch self {
    case .overview: [.pace]
    case .windows: [.weeks]
    case .spending: [.spendingModels, .spendingProjects, .conversations, .turns, .spendingAgentTypes, .spendingSkills]
    case .waste: [.wasteKinds]
    case .rate: [.rateValues]
    default: nil
    }
  }

  var group: Stat.Group? {
    switch self {
    case .output: .output
    case .habits: .habits
    case .efficiency: .efficiency
    case .other: .other
    default: nil
    }
  }

  var title: LocalizedStringResource {
    switch self {
    case .overview: .statsPageOverview
    case .pace: .statsGroupPace
    case .windows: .statsPageWindows
    case .weeks: .statsChartWeeks
    case .spending: .statsPageSpending
    case .spendingModels, .models: .statsBreakdownModels
    case .spendingProjects, .projects: .statsBreakdownProjects
    case .conversations: .statsConversations
    case .turns: .statsTurns
    case .spendingAgentTypes, .agentTypes: .statsBreakdownAgentTypes
    case .spendingSkills, .skills: .statsBreakdownSkills
    case .waste: .statsPageWaste
    case .wasteKinds: .statsPageWasteKinds
    case .rate: .statsPageRate
    case .rateValues: .statsPageRateValues
    case .output: .statsGroupOutput
    case .habits: .statsGroupHabits
    case .efficiency: .statsGroupEfficiency
    case .other: .statsGroupOther
    case .apps: .statsBreakdownApps
    case .efforts: .statsBreakdownEfforts
    case .tools: .statsBreakdownTools
    case .mcpServers: .statsBreakdownMcpServers
    case .askedCommands: .statsBreakdownAskedCommands
    case .hours: .statsBreakdownHours
    }
  }

  var symbol: String {
    switch self {
    case .overview: "gauge.with.dots.needle.50percent"
    case .pace: "speedometer"
    case .windows: "calendar"
    case .weeks: "calendar.badge.clock"
    case .spending: "chart.pie"
    case .spendingModels, .models: "cpu"
    case .spendingProjects, .projects: "folder"
    case .conversations: "bubble.left.and.bubble.right"
    case .turns: "text.bubble"
    case .spendingAgentTypes, .agentTypes: "person.2"
    case .spendingSkills, .skills: "wand.and.stars"
    case .waste: "arrow.3.trianglepath"
    case .wasteKinds: "list.bullet"
    case .rate: "arrow.left.arrow.right"
    case .rateValues: "number"
    case .output: "text.alignleft"
    case .habits: "repeat"
    case .efficiency: "bolt"
    case .other: "ellipsis.circle"
    case .apps: "macwindow"
    case .efforts: "dial.medium"
    case .tools: "hammer"
    case .mcpServers: "server.rack"
    case .askedCommands: "terminal"
    case .hours: "clock"
    }
  }
}
