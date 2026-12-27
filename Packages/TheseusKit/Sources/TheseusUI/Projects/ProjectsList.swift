import ClaudeWorkspace
import Foundation
import TheseusCore

/// How the Projects window's sidebar orders its projects.
package enum ProjectsListOrder: Int, CaseIterable, Codable {
  case name, lastActive, attention
}

/// How lately a project was active to list in the Projects window's sidebar.
package enum ProjectsRecency: Int, CaseIterable, Codable {
  case any, today, week, month

  /// The earliest activity that counts, nil when any does.
  func start(now: Date, calendar: Calendar) -> Date? {
    let days: Int

    switch self {
    case .any: return nil
    case .today: days = 0
    case .week: days = 7
    case .month: days = 30
    }

    return calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now))
  }
}

/// The Projects window's sidebar as its filter bar sets it.
package struct ProjectsListStyle: Codable, Equatable {
  package var order = ProjectsListOrder.name
  package var grouping = SidebarStyle.Grouping.none
  package var recency = ProjectsRecency.any

  package init() {}
}

/// Projects under a header, or under none when nothing groups them.
package struct ProjectsListGroup {
  package let title: String?
  package let projects: [ProjectConversations]

  package init(title: String?, projects: [ProjectConversations]) {
    self.title = title
    self.projects = projects
  }
}

/// The projects the sidebar lists.
package struct ProjectsList {
  /// In order, whatever groups them, for the arrangement with no room for headers.
  package let projects: [ProjectConversations]
  package let groups: [ProjectsListGroup]
}

/// The sidebar's projects in `style`'s order and groups, without those last active before its recency. One with no
/// conversations yet always lists. `projects` come by name, which
/// also orders projects that tie. A project takes the status of its conversation that most needs attention.
@MainActor
package func projectsList(_ projects: [ProjectConversations], style: ProjectsListStyle, now: Date, calendar: Calendar = .current) -> ProjectsList {
  let start = style.recency.start(now: now, calendar: calendar) ?? .distantPast
  // Keys are worked out once per project, not per comparison, since a status reads each session's whole state.
  let keyed = projects.enumerated().map { index, project in
    (
      project: project,
      index: index,
      status: project.sessions.map { SidebarStatus($0) }.min { $0.rawValue < $1.rawValue } ?? .idle,
      active: project.sessions.map(\.lastActive).max() ?? .distantPast
    )
  }.filter { $0.project.sessions.isEmpty || $0.active >= start }
  let ordered = keyed.sorted { first, second in
    switch style.order {
    case .name: first.index < second.index
    case .lastActive: (second.active, first.index) < (first.active, second.index)
    case .attention: (first.status.rawValue, second.active, first.index) < (second.status.rawValue, first.active, second.index)
    }
  }

  let groups: [ProjectsListGroup]

  switch style.grouping {
  case .none:
    groups = [ProjectsListGroup(title: nil, projects: ordered.map(\.project))]
  case .date:
    groups = dateSections(ordered, date: \.active, byHour: false, now: now, calendar: calendar).map { ProjectsListGroup(title: $0.title, projects: $0.items.map(\.project)) }
  case .status:
    groups = SidebarStatus.allCases.map { status in
      ProjectsListGroup(title: status.title, projects: ordered.filter { $0.status == status }.map(\.project))
    }.filter { !$0.projects.isEmpty }
  }

  return ProjectsList(projects: ordered.map(\.project), groups: groups)
}
