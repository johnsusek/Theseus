import AppKit

/// The sidebar rows under Conversations, each showing its own pane in their place: what the projects hold and run, then what Claude
/// is configured with.
public enum ProjectsSection: String, CaseIterable, Sendable {
  case bookmarks, artifacts, run, triggers, search
  case skills, agents, memories, instructions, plugins, mcpServers, hooks, permissions, doctor, coach

  /// The rows under the Configuration header.
  static let configuration: [ProjectsSection] = [.skills, .agents, .memories, .instructions, .plugins, .mcpServers, .hooks, .permissions, .doctor, .coach]

  /// Whether each configuration row is a file of its own, rather than an entry in a settings file.
  var rowsAreFiles: Bool { [.skills, .agents, .memories, .instructions].contains(self) }

  var title: String {
    switch self {
    case .bookmarks: String(localized: .projectsSectionBookmarks)
    case .search: String(localized: .projectsSectionSearch)
    case .artifacts: String(localized: .projectsSectionArtifacts)
    case .run: String(localized: .projectsSectionRun)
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
    case .coach: String(localized: .projectsSectionCoach)
    }
  }

  var symbol: String {
    switch self {
    case .bookmarks: "bookmark"
    case .search: "magnifyingglass"
    case .artifacts: "fossil.shell"
    case .run: "play"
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
    case .coach: "megaphone"
    }
  }
}

extension ProjectsWindowController {
  func makePane(_ section: ProjectsSection) -> SectionPane {
    switch section {
    case .bookmarks:
      return ProjectsBookmarksPane(services: services)
    case .search:
      return ProjectsSearchPane(services: services)
    case .artifacts:
      return ProjectsArtifactsPane(services: services)
    case .run:
      return ProjectsServersPane(services: services)
    case .triggers:
      return ProjectsTriggersPane(services: services)
    case .skills, .agents, .memories, .instructions, .plugins, .mcpServers, .hooks, .permissions:
      return ConfigPane(services: services, section: section)
    case .doctor:
      let doctor = DoctorPane(services: services)
      doctor.onShow = { [unowned self] in sidebar.pick($0) }
      return doctor
    case .coach:
      return CoachPane(services: services)
    }
  }
}
