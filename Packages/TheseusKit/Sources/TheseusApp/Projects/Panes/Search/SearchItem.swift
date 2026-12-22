import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// The kinds of thing the Search row finds, in the order their groups list.
enum SearchKind: String, CaseIterable {
  case conversations, messages, bookmarks, artifacts, servers, triggers

  var title: String {
    switch self {
    case .conversations: String(localized: .projectsConversations)
    case .messages: String(localized: .projectsSearchMessages)
    case .bookmarks: String(localized: .projectsSectionBookmarks)
    case .artifacts: String(localized: .projectsSectionArtifacts)
    case .servers: String(localized: .projectsSectionServers)
    case .triggers: String(localized: .projectsSectionTriggers)
    }
  }

  /// The sidebar row that lists this kind, nil for conversations and messages.
  var section: ProjectsSection? {
    switch self {
    case .conversations, .messages: nil
    case .bookmarks: .bookmarks
    case .artifacts: .artifacts
    case .servers: .servers
    case .triggers: .triggers
    }
  }
}

/// A section whose rows the Search row lists among its results.
@MainActor
protocol SearchableSection {
  func searchItems(matching query: String) -> [SearchItem]
}

/// One thing the Search row found, with what its row shows.
@MainActor
enum SearchItem {
  case conversation(Session)
  case message(SearchHit)
  case bookmark(ProjectsBookmark)
  case artifact(ListedArtifact, updated: Date?)
  case server(ProjectsServer)
  case trigger(ProjectsTrigger)

  struct ID: Hashable {
    let kind: SearchKind
    let key: AnyHashable
  }

  var kind: SearchKind {
    switch self {
    case .conversation: .conversations
    case .message: .messages
    case .bookmark: .bookmarks
    case .artifact: .artifacts
    case .server: .servers
    case .trigger: .triggers
    }
  }

  /// The id of the row in its own section's table, which Show in reveals.
  var key: AnyHashable {
    switch self {
    case .conversation(let session): session.id
    case .message(let hit): hit.target
    case .bookmark(let bookmark): bookmark.link.id
    case .artifact(let listed, _): listed.key
    case .server(let server): server.id
    case .trigger(let trigger): trigger.id
    }
  }

  var id: ID { ID(kind: kind, key: key) }

  var name: String {
    switch self {
    case .conversation(let session): session.rowTitle
    case .message(let hit): hit.title
    case .bookmark(let bookmark): bookmark.title
    case .artifact(let listed, _): listed.name
    case .server(let server): server.name
    case .trigger(let trigger): trigger.item.name
    }
  }

  var mark: Mark? {
    switch self {
    case .conversation(let session): SessionMark(session)?.mark
    case .message: Mark(symbol: "text.bubble")
    case .bookmark(let bookmark): Mark(symbol: bookmark.isMissing ? "exclamationmark.triangle" : bookmark.link.symbol, label: bookmark.isMissing ? String(localized: .bookmarkMissing(name: bookmark.title)) : nil)
    case .artifact(let listed, _): Mark(symbol: listed.artifact.isApplet ? "app.dashed" : "doc.richtext", label: listed.kindTitle)
    case .server(let server): server.mark
    case .trigger(let trigger): trigger.item.mark(agentOn: trigger.agentOn)
    }
  }

  /// What sets the row apart, other than a message's snippet: a conversation's status, a bookmark's place, an artifact's kind, a
  /// server's command and a trigger's state.
  var detail: String {
    switch self {
    case .conversation(let session): SidebarStatus(session).title
    case .message: ""
    case .bookmark(let bookmark): bookmark.location
    case .artifact(let listed, _): listed.kindTitle
    case .server(let server): server.problem ?? server.command
    case .trigger(let trigger): triggerStateText(trigger.item, agentOn: trigger.agentOn)
    }
  }

  var projectPath: String {
    switch self {
    case .conversation(let session): session.project?.path.path ?? ""
    case .message(let hit): hit.project
    case .bookmark(let bookmark): bookmark.link.project
    case .artifact(let listed, _): (listed.projectPath ?? listed.folder).path
    case .server(let server): server.project.path
    case .trigger(let trigger): trigger.project.path
    }
  }

  var projectName: String {
    switch self {
    case .conversation(let session): session.project?.name ?? ""
    case .message(let hit): URL(filePath: hit.project).lastPathComponent
    case .bookmark(let bookmark): bookmark.projectName
    case .artifact(let listed, _): listed.projectName ?? String(localized: .projectsArtifactsLibrary)
    case .server(let server): server.projectName
    case .trigger(let trigger): trigger.projectName
    }
  }

  var date: Date? {
    switch self {
    case .conversation(let session): session.lastActive
    case .message(let hit): hit.date
    case .bookmark, .server: nil
    case .artifact(_, let updated): updated
    case .trigger(let trigger): trigger.item.runs.first?.started
    }
  }
}
