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

/// One project's conversations as the Projects window lists them.
package struct ProjectConversations {
  package let project: Project
  /// Unarchived conversations without the subagents under them: pinned first, then by attention.
  package let sessions: [Session]
  /// The status of the conversation that needs attention first, and when the newest was last active.
  let rank: Int
  let lastActive: Date
}

package struct ProjectsLayout {
  /// Every project with conversations to list, by name.
  package let projects: [ProjectConversations]
  /// The subagents under each conversation, oldest first.
  package let children: [ObjectIdentifier: [Session]]

  /// The projects as the table groups them: the one whose conversation needs attention first, then the last active.
  package var byAttention: [ProjectConversations] { projects.sorted { ($0.rank, $1.lastActive) < ($1.rank, $0.lastActive) } }
}

/// The Projects window's rows. A project lists while its folder `exists` and it has an unarchived conversation, which is one with a
/// transcript or a turn, or one that waits or works.
@MainActor
package func projectsLayout(_ projects: [Project], exists: (URL) -> Bool) -> ProjectsLayout {
  var children: [ObjectIdentifier: [Session]] = [:]

  func lists(_ session: Session) -> Bool {
    let status = SidebarStatus(session)
    guard !session.isArchived, listsSession(session, archived: false) || status == .waiting || status == .working else { return false }

    let shown = session.children.filter(lists).sorted { ($0.createdAt ?? $0.updatedAt) < ($1.createdAt ?? $1.updatedAt) }

    if !shown.isEmpty { children[ObjectIdentifier(session)] = shown }

    return true
  }

  let listed = projects.compactMap { project -> ProjectConversations? in
    let ordered = sidebarOrder(project.rootSessions.filter(lists), .attention)
    guard !ordered.isEmpty, exists(project.path) else { return nil }

    let rank = ordered.map { SidebarStatus($0).rawValue }.min() ?? SidebarStatus.idle.rawValue
    return ProjectConversations(project: project, sessions: ordered.filter(\.isPinned) + ordered.filter { !$0.isPinned }, rank: rank, lastActive: ordered.map(\.lastActive).max() ?? .distantPast)
  }
  let named = listed.sorted { first, second in
    let order = first.project.name.localizedStandardCompare(second.project.name)
    return order == .orderedSame ? first.project.path.path < second.project.path.path : order == .orderedAscending
  }
  return ProjectsLayout(projects: named, children: children)
}
