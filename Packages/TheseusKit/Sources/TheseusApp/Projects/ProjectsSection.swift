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

/// A section's pane, which lists one project's things when the sidebar picks the section under that project.
@MainActor
protocol ScopedPane: SectionPane {
  /// The path of the project whose things list, nil for every project's.
  var scope: String? { get set }
  /// How many things the project at `path` has, or every project when nil. Nil for a section that counts nothing, whose row always lists.
  func count(in path: String?) -> Int?
}

extension ScopedPane {
  var badge: Int? { count(in: nil).flatMap { $0 == 0 ? nil : $0 } }
}

extension ProjectsWindowController {
  func makePane(_ section: ProjectsSection) -> ScopedPane {
    switch section {
    case .bookmarks: ProjectsBookmarksPane(services: services)
    case .search: ProjectsSearchPane(services: services)
    case .artifacts: ProjectsArtifactsPane(services: services)
    case .servers: ProjectsServersPane(services: services)
    case .triggers: ProjectsTriggersPane(services: services)
    }
  }
}
