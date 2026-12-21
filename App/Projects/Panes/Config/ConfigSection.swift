import Foundation

/// How a config pane titles its columns, its empty list and its count.
extension ProjectsSection {
  /// Where the item applies, a memory's type, or a server's status.
  var kindTitle: String {
    switch self {
    case .memories: String(localized: .projectsConfigColumnType)
    case .mcpServers: String(localized: .projectsColumnStatus)
    default: String(localized: .projectsConfigColumnScope)
    }
  }

  /// The filters over the section's table: memories by type, MCP servers by status. Both pick a row's `category`.
  var filters: [PaneFilter] {
    let all = PaneFilter.Option(value: "", title: String(localized: .projectsFilterAll))

    switch self {
    case .memories:
      let types = Memory.types.map { PaneFilter.Option(value: $0, title: Memory.title(ofType: $0)) }
      return [PaneFilter(id: "category", label: kindTitle, options: [all] + types)]
    case .mcpServers:
      let statuses = ConfigRow.statuses.map { PaneFilter.Option(value: $0, title: ConfigRow.statusTitle($0)) }
      return [PaneFilter(id: "category", label: kindTitle, options: [all] + statuses, isPopUp: true)]
    default:
      return []
    }
  }

  var detailTitle: String {
    switch self {
    case .instructions: String(localized: .projectsConfigColumnPath)
    case .mcpServers: String(localized: .projectsConfigColumnCommand)
    default: String(localized: .projectsConfigColumnDescription)
    }
  }

  var noteTitle: String {
    switch self {
    case .plugins: String(localized: .projectsConfigColumnVersion)
    case .mcpServers: String(localized: .projectsConfigColumnTools)
    default: String(localized: .projectsColumnUpdated)
    }
  }

  var emptyTitle: String {
    switch self {
    case .agents: String(localized: .projectsConfigEmptyAgents)
    case .memories: String(localized: .projectsConfigEmptyMemories)
    case .instructions: String(localized: .projectsConfigEmptyInstructions)
    case .plugins: String(localized: .projectsConfigEmptyPlugins)
    case .mcpServers: String(localized: .projectsConfigEmptyMcpServers)
    default: String(localized: .projectsConfigEmptySkills)
    }
  }

  /// "4 skills", for the window's subtitle.
  func count(_ count: Int) -> String {
    switch self {
    case .agents: String(localized: .projectsConfigCountAgents(count: count))
    case .memories: String(localized: .projectsConfigCountMemories(count: count))
    case .instructions: String(localized: .projectsConfigCountInstructions(count: count))
    case .plugins: String(localized: .projectsConfigCountPlugins(count: count))
    case .mcpServers: String(localized: .projectsConfigCountMcpServers(count: count))
    default: String(localized: .projectsConfigCountSkills(count: count))
    }
  }
}
