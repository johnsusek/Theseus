import AppKit

/// The sidebar rows under Conversations, each showing its own pane in their place.
public enum ProjectsSection: String, CaseIterable {
  case bookmarks, search, artifacts, servers, triggers

  var title: String {
    switch self {
    case .bookmarks: String(localized: .projectsSectionBookmarks)
    case .search: String(localized: .projectsSectionSearch)
    case .artifacts: String(localized: .projectsSectionArtifacts)
    case .servers: String(localized: .projectsSectionServers)
    case .triggers: String(localized: .projectsSectionTriggers)
    }
  }

  var symbol: String {
    switch self {
    case .bookmarks: "bookmark"
    case .search: "magnifyingglass"
    case .artifacts: "fossil.shell"
    case .servers: "play"
    case .triggers: "bolt"
    }
  }
}

extension ProjectsWindowController {
  func makePane(_ section: ProjectsSection) -> SectionPane {
    switch section {
    case .bookmarks: ProjectsBookmarksPane(services: services)
    case .search: ProjectsSearchPane(services: services)
    case .artifacts: ProjectsArtifactsPane(services: services)
    case .servers: ProjectsServersPane(services: services)
    case .triggers: ProjectsTriggersPane(services: services)
    }
  }
}
