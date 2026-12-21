import AppKit

/// The sidebar rows under Conversations. Bookmarks narrows the conversations; every other row shows its own pane in their place.
enum ProjectsSection: String, CaseIterable {
  case bookmarks, search, artifacts, servers, triggers, skills, agents, memories, instructions, plugins, mcpServers, hooks, permissions, doctor

  var title: String {
    switch self {
    case .bookmarks: String(localized: .projectsSectionBookmarks)
    case .search: String(localized: .projectsSectionSearch)
    case .artifacts: String(localized: .projectsSectionArtifacts)
    case .servers: String(localized: .projectsSectionServers)
    case .triggers: String(localized: .projectsSectionTriggers)
    case .skills: String(localized: .projectsSectionSkills)
    case .agents: String(localized: .projectsSectionAgents)
    case .memories: String(localized: .projectsSectionMemories)
    case .instructions: String(localized: .projectsSectionInstructions)
    case .plugins: String(localized: .projectsSectionPlugins)
    case .mcpServers: String(localized: .projectsSectionMcpServers)
    case .hooks: String(localized: .projectsSectionHooks)
    case .permissions: String(localized: .projectsSectionPermissions)
    case .doctor: String(localized: .projectsSectionDoctor)
    }
  }

  var symbol: String {
    switch self {
    case .bookmarks: "bookmark"
    case .search: "magnifyingglass"
    case .artifacts: "fossil.shell"
    case .servers: "play"
    case .triggers: "bolt"
    case .skills: "graduationcap"
    case .agents: "person.2"
    case .memories: "brain"
    case .instructions: "doc.plaintext"
    case .plugins: "puzzlepiece.extension"
    case .mcpServers: "point.3.connected.trianglepath.dotted"
    case .hooks: "terminal"
    case .permissions: "hand.raised"
    case .doctor: "stethoscope"
    }
  }
}

/// A sidebar row's own list over the selected item's detail, shown in place of the conversations while the row is picked.
@MainActor
protocol ProjectsPane: NSViewController {
  /// The count beside the row in the sidebar, nil for none. The window reads it while observing, so an `@Observable` source keeps
  /// the badge current.
  var badge: Int? { get }
  /// The window's subtitle while the pane shows, read while observing like `badge`.
  var subtitle: String { get }
  /// The toolbar field's text, which the pane's list matches.
  func find(_ text: String)
  /// The sidebar picked the pane's row, which shows it in place of the conversations or another pane.
  func didShow()
  /// The filters over the pane's table, nil for a section without any.
  var filterBar: PaneFilterBar? { get }
  /// The pane's list, whose selected row Back and Forward keep.
  var rowTable: RowSelecting { get }
}

extension ProjectsPane {
  func didShow() {}

  var filterBar: PaneFilterBar? { nil }

  /// What sits under the list, which Show Preview collapses as it does the conversations' preview.
  var detailItem: NSSplitViewItem? { (self as? NSSplitViewController)?.splitViewItems.last }
}

extension ProjectsWindowController {
  /// The pane for `section`, nil for Bookmarks, which shows the conversations.
  func makePane(_ section: ProjectsSection) -> ProjectsPane? {
    switch section {
    case .bookmarks: return nil
    case .search: return ProjectsSearchPane(services: services)
    case .artifacts: return ProjectsArtifactsPane(services: services)
    case .servers: return ProjectsServersPane(services: services)
    case .triggers: return ProjectsTriggersPane(services: services)
    case .skills, .agents, .memories, .instructions, .plugins, .mcpServers, .hooks, .permissions: return ProjectsConfigPane(services: services, section: section)
    case .doctor:
      let doctor = ProjectsDoctorPane(services: services)
      doctor.onShow = { [unowned self] in sidebar.pick($0) }
      return doctor
    }
  }
}
