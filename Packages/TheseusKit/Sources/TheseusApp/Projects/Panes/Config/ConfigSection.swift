import ClaudeWorkspace
import Foundation
import TheseusCore

/// How a config pane titles its columns, its empty list and its count.
extension ProjectsSection {
  /// Where the item applies, a memory's type, a server's status, or what a permission rule does.
  var kindTitle: String {
    switch self {
    case .memories: String(localized: .projectsConfigColumnType)
    case .mcpServers: String(localized: .projectsColumnStatus)
    case .permissions: String(localized: .projectsPermissionsColumnBehavior)
    default: String(localized: .projectsConfigColumnScope)
    }
  }

  /// The filters over the section's table: memories by type, MCP servers by status, both picking a row's `category`, and the
  /// settings-file segments at the trailing end wherever rows come from scoped files.
  var filters: [PaneFilter] {
    let all = PaneFilter.Option(value: "", title: String(localized: .projectsFilterAll))
    let scope = scopes.isEmpty ? [] : [PaneFilter(id: "scope", label: String(localized: .projectsFilterSettingsFile), options: scopeOptions(adding: []), isTrailing: true)]

    switch self {
    case .memories:
      let types = Memory.types.map { PaneFilter.Option(value: $0, title: Memory.title(ofType: $0), symbol: Memory.symbol(ofType: $0)) }
      return [PaneFilter(id: "category", label: kindTitle, options: [all] + types)]
    case .mcpServers:
      let statuses = ConfigRow.statuses.map { PaneFilter.Option(value: $0, title: ConfigRow.statusTitle($0), symbol: ConfigRow.statusSymbol($0)) }
      return [PaneFilter(id: "category", label: kindTitle, options: [all] + statuses)] + scope
    case .permissions:
      let behaviors = ClaudeConfig.Behavior.allCases.map { PaneFilter.Option(value: $0.key, title: $0.title, symbol: $0.symbol) }
      let layouts = [PaneFilter.Option(value: "levels", title: String(localized: .projectsPermissionsLevels), symbol: "list.bullet.indent"), PaneFilter.Option(value: "combined", title: String(localized: .projectsPermissionsCombined), symbol: "list.bullet")]
      return [PaneFilter(id: "category", label: String(localized: .projectsPermissionsColumnResolved), options: [all] + behaviors), PaneFilter(id: "layout", label: String(localized: .projectsPermissionsLayout), options: layouts)] + scope
    default:
      return scope
    }
  }

  /// The scopes the settings-file segments always offer; Managed and claude.ai join them only while a row comes from there.
  var scopes: [ClaudeConfig.Scope] {
    switch self {
    case .skills, .agents: [.user, .project]
    case .instructions, .plugins, .mcpServers, .hooks, .permissions: [.user, .project, .local]
    default: []
    }
  }

  /// All, then `scopes` and the extra ones in `present`, in the order the CLI ranks files from user to managed.
  func scopeOptions(adding present: Set<ClaudeConfig.Scope>) -> [PaneFilter.Option] {
    let offered = ClaudeConfig.Scope.allCases.filter { scopes.contains($0) || present.contains($0) }
    return [PaneFilter.Option(value: "", title: String(localized: .projectsFilterAll))] + offered.map { PaneFilter.Option(value: $0.rawValue, title: scopeTitle($0), symbol: scopeSymbol($0)) }
  }

  private func scopeSymbol(_ scope: ClaudeConfig.Scope) -> String {
    switch scope {
    case .user: "person"
    case .claudeAI: "cloud"
    case .project: "folder"
    case .local: "laptopcomputer"
    case .managed: "building.2"
    }
  }

  /// The file or folder a scope's items come from, for the segments' tooltip; every one of them for All.
  func scopeFile(_ scope: ClaudeConfig.Scope?) -> String {
    guard let scope else { return scopes.map(scopeFile).joined(separator: "\n") }

    let config = (ClaudePaths.configDirectory.path as NSString).abbreviatingWithTildeInPath
    let state = (ClaudePaths.globalConfig.path as NSString).abbreviatingWithTildeInPath
    let managed = ClaudePaths.managedDirectory.path

    switch (self, scope) {
    case (.skills, .user): return "\(config)/skills"
    case (.skills, .claudeAI): return "\(config)/skills/synced"
    case (.skills, _): return ".claude/skills"
    case (.agents, .user): return "\(config)/agents"
    case (.agents, _): return ".claude/agents"
    case (.instructions, .user): return "\(config)/CLAUDE.md"
    case (.instructions, .managed): return "\(managed)/CLAUDE.md"
    case (.instructions, .local): return "CLAUDE.local.md"
    case (.instructions, _): return "CLAUDE.md"
    case (.mcpServers, .project): return ".mcp.json"
    case (.mcpServers, _): return state
    case (_, .claudeAI): return "\(config)/plugins/synced"
    case (_, .user): return "\(config)/settings.json"
    case (_, .project): return ".claude/settings.json"
    case (_, .local): return ".claude/settings.local.json"
    case (_, .managed): return "\(managed)/managed-settings.json\n\(managed)/managed-settings.d"
    }
  }

  var detailTitle: String {
    switch self {
    case .instructions: String(localized: .projectsConfigColumnPath)
    case .mcpServers, .hooks: String(localized: .projectsConfigColumnCommand)
    case .permissions: String(localized: .projectsPermissionsColumnSource)
    default: String(localized: .projectsConfigColumnDescription)
    }
  }

  var noteTitle: String {
    switch self {
    case .plugins: String(localized: .projectsConfigColumnVersion)
    case .mcpServers: String(localized: .projectsConfigColumnTools)
    case .hooks: String(localized: .projectsConfigColumnMatcher)
    default: String(localized: .projectsColumnUpdated)
    }
  }

  /// A scope's name. In Hooks and Permissions, which read settings files, the project's committed file is Shared, as the CLI's docs call
  /// it, so the scope does not read as the project a row belongs to.
  func scopeTitle(_ scope: ClaudeConfig.Scope) -> String {
    guard scope == .project, self == .hooks || self == .permissions else { return scope.title }

    return String(localized: .projectsConfigScopeShared)
  }

  var emptyTitle: String {
    switch self {
    case .agents: String(localized: .projectsConfigEmptyAgents)
    case .hooks: String(localized: .projectsConfigEmptyHooks)
    case .permissions: String(localized: .projectsPermissionsEmpty)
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
    case .hooks: String(localized: .projectsConfigCountHooks(count: count))
    case .permissions: String(localized: .projectsPermissionsCount(count: count))
    case .memories: String(localized: .projectsConfigCountMemories(count: count))
    case .instructions: String(localized: .projectsConfigCountInstructions(count: count))
    case .plugins: String(localized: .projectsConfigCountPlugins(count: count))
    case .mcpServers: String(localized: .projectsConfigCountMcpServers(count: count))
    default: String(localized: .projectsConfigCountSkills(count: count))
    }
  }
}
