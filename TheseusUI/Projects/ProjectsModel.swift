import ClaudeWorkspace
import Foundation
import TheseusCore

/// How many conversations wait on you, work, and hold replies not yet read.
package struct ConversationTally: Equatable {
  package var waiting = 0
  package var working = 0
  package var unread = 0

  @MainActor
  package init(_ sessions: [Session]) {
    for session in sessions {
      switch SidebarStatus(session) {
      case .waiting: waiting += 1
      case .working: working += 1
      case .unread: unread += 1
      case .idle: break
      }
    }
  }
}

/// What the Projects window's table groups its conversations by.
package enum ProjectsGrouping: Int, CaseIterable, Codable {
  case project, none, date, status
}

/// The conversations the filter keeps while it is on: any with a checked status, and pinned ones when Pinned is checked.
package struct ProjectsFilter: Codable, Equatable {
  package var isOn = false
  package var statuses: Set<SidebarStatus> = [.waiting, .unread]
  package var keepsPinned = false

  @MainActor
  package func keeps(_ session: Session) -> Bool { !isOn || statuses.contains(SidebarStatus(session)) || (keepsPinned && session.isPinned) }
}

/// How the Projects window lists conversations, kept across launches.
package struct ProjectsStyle: Codable, Equatable {
  package var grouping = ProjectsGrouping.project
  package var order = SidebarStyle.Order.attention
  /// The order runs backwards, from a second click on its column's header.
  package var isReversed = false
  package var filter = ProjectsFilter()
  /// Archived conversations join whatever else lists, with the filter on or off.
  package var showsArchived = false
  /// The selected conversation's transcript shows under the list.
  package var showsPreview = true
  /// Conversations show as cards rather than rows.
  package var showsTiles = false

  package init() {}
}

/// One project's conversations as the Projects window lists them.
package struct ProjectConversations {
  package let project: Project
  /// The conversations without the subagents under them, unfiltered and in no particular order.
  package let sessions: [Session]
}

package struct ProjectsLayout {
  /// Every project with conversations to list, by name.
  package let projects: [ProjectConversations]
  /// The subagents under each conversation, oldest first.
  package let children: [ObjectIdentifier: [Session]]
}

/// The Projects window's sidebar rows. A project lists while its folder `exists` and it has a conversation to list, which is one with
/// a transcript or a turn, or one that waits or works, and is unarchived unless `showsArchived`.
@MainActor
package func projectsLayout(_ projects: [Project], showsArchived: Bool = false, exists: (URL) -> Bool) -> ProjectsLayout {
  var children: [ObjectIdentifier: [Session]] = [:]

  func lists(_ session: Session) -> Bool {
    let status = SidebarStatus(session)
    guard showsArchived || !session.isArchived, listsSession(session, archived: showsArchived) || status == .waiting || status == .working else { return false }

    let shown = session.children.filter(lists).sorted { ($0.createdAt ?? $0.updatedAt) < ($1.createdAt ?? $1.updatedAt) }

    if !shown.isEmpty { children[ObjectIdentifier(session)] = shown }

    return true
  }

  let listed = projects.compactMap { project -> ProjectConversations? in
    let sessions = project.rootSessions.filter(lists)
    guard !sessions.isEmpty, exists(project.path) else { return nil }

    return ProjectConversations(project: project, sessions: sessions)
  }
  let named = listed.sorted { first, second in
    let order = first.project.name.localizedStandardCompare(second.project.name)
    return order == .orderedSame ? first.project.path.path < second.project.path.path : order == .orderedAscending
  }
  return ProjectsLayout(projects: named, children: children)
}

/// A group row of the table: a project, a status or a stretch of time, holding its conversations in order.
package struct ProjectsGroup {
  package enum Kind {
    case project(Project), status(SidebarStatus), date
  }

  /// Stable across reloads, so the table keeps the row's place and whether it is open.
  package let id: String
  package let title: String
  package let kind: Kind
  package let sessions: [Session]

  package var project: Project? {
    guard case .project(let project) = kind else { return nil }

    return project
  }
}

/// The table's rows: groups, or the conversations themselves when nothing groups them.
package enum ProjectsRows {
  case grouped([ProjectsGroup])
  case flat([Session])
}

package struct ProjectsTable {
  package let rows: ProjectsRows
  /// The subagents the filter leaves under each conversation.
  package let children: [ObjectIdentifier: [Session]]
}

/// Pinned conversations first, then `style`'s order. Tiles put the conversations that wait or are unread ahead of the rest.
@MainActor
func projectsOrder(_ sessions: [Session], _ style: ProjectsStyle) -> [Session] {
  let ordered = sidebarOrder(sessions, style.order)
  let run = style.isReversed ? ordered.reversed() : ordered
  let pinnedFirst = run.filter(\.isPinned) + run.filter { !$0.isPinned }
  guard style.showsTiles else { return pinnedFirst }

  let needsLook = { (session: Session) in [.waiting, .unread].contains(SidebarStatus(session)) }
  return pinnedFirst.filter(needsLook) + pinnedFirst.filter { !needsLook($0) }
}

/// The table for `scope`'s conversations, or every project's when nil. A conversation stays while the filter keeps it, `only` takes
/// it and its title or project name holds `search`, or while any subagent under it stays. Project groups list only across projects
/// and follow the order by their conversations; status and date groups keep their own order.
@MainActor
package func projectsTable(_ layout: ProjectsLayout, scope: URL?, style: ProjectsStyle, search: String = "", only: (Session) -> Bool = { _ in true }, now: Date, calendar: Calendar = .current) -> ProjectsTable {
  var children: [ObjectIdentifier: [Session]] = [:]
  let text = search.trimmingCharacters(in: .whitespaces)

  func matches(_ session: Session) -> Bool {
    text.isEmpty || session.rowTitle.localizedCaseInsensitiveContains(text) || (session.agentRoot ?? session).project?.name.localizedCaseInsensitiveContains(text) == true
  }

  func kept(_ session: Session) -> Bool {
    let shown = (layout.children[ObjectIdentifier(session)] ?? []).filter(kept)

    if !shown.isEmpty { children[ObjectIdentifier(session)] = shown }

    return (style.filter.keeps(session) && only(session) && matches(session)) || !shown.isEmpty
  }

  let projects = layout.projects.filter { scope == nil || $0.project.path == scope }
  let sessions = projectsOrder(projects.flatMap(\.sessions).filter(kept), style)

  switch style.grouping {
  case .project where scope == nil:
    let groups = projects.compactMap { entry -> ProjectsGroup? in
      let shown = sessions.filter { $0.project === entry.project }
      guard !shown.isEmpty else { return nil }

      return ProjectsGroup(id: "project:" + entry.project.path.path, title: entry.project.name, kind: .project(entry.project), sessions: shown)
    }
    return ProjectsTable(rows: .grouped(projectGroupOrder(groups, style)), children: children)
  case .project, .none:
    return ProjectsTable(rows: .flat(sessions), children: children)
  case .status:
    let groups = SidebarStatus.allCases.map { status in
      ProjectsGroup(id: "status:\(status.rawValue)", title: status.title, kind: .status(status), sessions: sessions.filter { SidebarStatus($0) == status })
    }
    return ProjectsTable(rows: .grouped(groups.filter { !$0.sessions.isEmpty }), children: children)
  case .date:
    let sections = dateSections(now: now, calendar: calendar)
    let groups = sections.enumerated().map { index, section in
      ProjectsGroup(id: "date:\(index)", title: section.title, kind: .date, sessions: sessions.filter { dateSection(of: $0.lastActive, in: sections) == index })
    }
    return ProjectsTable(rows: .grouped(groups.filter { !$0.sessions.isEmpty }), children: children)
  }
}

/// Project groups by the conversation in each that comes first in the order: the one needing attention first, the newest, or by name.
@MainActor
private func projectGroupOrder(_ groups: [ProjectsGroup], _ style: ProjectsStyle) -> [ProjectsGroup] {
  let rank = { (group: ProjectsGroup) in group.sessions.map { SidebarStatus($0).rawValue }.min() ?? SidebarStatus.idle.rawValue }
  let newest = { (group: ProjectsGroup) in group.sessions.map(\.lastActive).max() ?? .distantPast }
  let created = { (group: ProjectsGroup) in group.sessions.map { $0.createdAt ?? $0.updatedAt }.max() ?? .distantPast }

  let ordered = groups.sorted { first, second in
    switch style.order {
    case .attention: (rank(first), newest(second)) < (rank(second), newest(first))
    case .lastActive: newest(first) > newest(second)
    case .created: created(first) > created(second)
    case .title: first.title.localizedStandardCompare(second.title) == .orderedAscending
    }
  }
  return style.isReversed ? ordered.reversed() : ordered
}
