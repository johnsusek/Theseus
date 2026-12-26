import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// The kinds of thing the Search row finds, in the order their groups list.
enum SearchKind: String, CaseIterable {
  case conversations, messages, bookmarks, library, run, triggers, configuration

  var title: String {
    switch self {
    case .conversations: String(localized: .projectsConversations)
    case .messages: String(localized: .projectsSearchMessages)
    case .bookmarks: String(localized: .projectsSectionBookmarks)
    case .library: String(localized: .projectsSectionLibrary)
    case .run: String(localized: .projectsSectionRun)
    case .triggers: String(localized: .projectsSectionTriggers)
    case .configuration: String(localized: .projectsConfiguration)
    }
  }

  var symbol: String {
    switch self {
    case .conversations: "tray.full"
    case .messages: "text.bubble"
    case .bookmarks: ProjectsSection.bookmarks.symbol
    case .library: ProjectsSection.library.symbol
    case .run: ProjectsSection.run.symbol
    case .triggers: ProjectsSection.triggers.symbol
    case .configuration: "gearshape"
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
  case libraryItem(ListedLibraryItem, updated: Date?)
  case server(ProjectsServer)
  case trigger(ProjectsTrigger)
  /// A skill, agent, memory, instructions file, plugin, MCP server, hook or permission rule, with the section that lists it.
  case config(ProjectsSection, ConfigRow)

  struct ID: Hashable {
    let kind: SearchKind
    let key: AnyHashable
  }

  var kind: SearchKind {
    switch self {
    case .conversation: .conversations
    case .message: .messages
    case .bookmark: .bookmarks
    case .libraryItem: .library
    case .server: .run
    case .trigger: .triggers
    case .config: .configuration
    }
  }

  /// The sidebar row that lists the thing, nil for a conversation or a message.
  var section: ProjectsSection? {
    switch self {
    case .conversation, .message: nil
    case .bookmark: .bookmarks
    case .libraryItem: .library
    case .server: .run
    case .trigger: .triggers
    case .config(let section, _): section
    }
  }

  /// The id of the row in its own section's table, which Show in reveals.
  var key: AnyHashable {
    switch self {
    case .conversation(let session): session.id
    case .message(let hit): hit.target
    case .bookmark(let bookmark): bookmark.link.id
    case .libraryItem(let listed, _): listed.key
    case .server(let server): server.id
    case .trigger(let trigger): trigger.id
    case .config(_, let row): row.id
    }
  }

  /// Unique among everything found; two configuration sections can each hold a row of one key.
  var id: ID {
    guard case .config(let section, let row) = self else { return ID(kind: kind, key: key) }

    return ID(kind: kind, key: [section.rawValue, row.id])
  }

  var name: String {
    switch self {
    case .conversation(let session): session.rowTitle
    case .message(let hit): hit.title
    case .bookmark(let bookmark): bookmark.title
    case .libraryItem(let listed, _): listed.name
    case .server(let server): server.name
    case .trigger(let trigger): trigger.item.name
    case .config(_, let row): row.name
    }
  }

  var mark: Mark? {
    switch self {
    case .conversation(let session): SessionMark(session)?.mark
    case .message: Mark(symbol: "text.bubble")
    case .bookmark(let bookmark): Mark(symbol: bookmark.isMissing ? "exclamationmark.triangle" : bookmark.link.symbol, label: bookmark.isMissing ? String(localized: .bookmarkMissing(name: bookmark.title)) : nil)
    case .libraryItem(let listed, _): listed.mark
    case .server(let server): server.mark
    case .trigger(let trigger): trigger.item.mark(agentOn: trigger.agentOn)
    case .config(let section, _): Mark(symbol: section.symbol, label: section.title)
    }
  }

  /// What sets the row apart, other than a message's snippet: a conversation's status, a bookmark's place, a library item's kind, a
  /// server's command, a trigger's state and a configuration item's description, path or command.
  var detail: String {
    switch self {
    case .conversation(let session): SidebarStatus(session).title
    case .message: ""
    case .bookmark(let bookmark): bookmark.location
    case .libraryItem(let listed, _): listed.kindTitle
    case .server(let server): server.problem ?? server.entry.command
    case .trigger(let trigger): triggerStateText(trigger.item, agentOn: trigger.agentOn)
    case .config(_, let row): row.detail
    }
  }

  /// Empty for a configuration item every project shares.
  var projectPath: String {
    switch self {
    case .conversation(let session): session.project?.path.path ?? ""
    case .message(let hit): hit.project
    case .bookmark(let bookmark): bookmark.link.project
    case .libraryItem(let listed, _): (listed.projectPath ?? listed.folder).path
    case .server(let server): server.project.path
    case .trigger(let trigger): trigger.project.path
    case .config(_, let row): row.project?.path ?? ""
    }
  }

  var projectName: String {
    switch self {
    case .conversation(let session): session.project?.name ?? ""
    case .message(let hit): URL(filePath: hit.project).lastPathComponent
    case .bookmark(let bookmark): bookmark.projectName
    case .libraryItem(let listed, _): listed.projectName ?? String(localized: .projectsLibraryAllProjects)
    case .server(let server): server.projectName
    case .trigger(let trigger): trigger.projectName
    case .config(_, let row): row.projectName
    }
  }

  var date: Date? {
    switch self {
    case .conversation(let session): session.lastActive
    case .message(let hit): hit.date
    case .bookmark, .server: nil
    case .libraryItem(_, let updated): updated
    case .trigger(let trigger): trigger.item.runs.first?.started
    case .config(_, let row): row.date
    }
  }

  /// The file the thing is, which a drag carries out; nil for a message, a server, a page's bookmark and a setting.
  var file: URL? {
    switch self {
    case .conversation(let session): session.transcriptFile
    case .message, .server: nil
    case .bookmark(let bookmark): bookmark.link.isFileBacked ? bookmark.path.map { URL(filePath: $0) } : nil
    case .libraryItem(let listed, _): listed.folder
    case .trigger(let trigger): URL(filePath: trigger.item.path)
    case .config(let section, let row): section.rowsAreFiles ? row.file : nil
    }
  }

  /// What the icon view shows: the plain document for a conversation, a library item's own icon, the file's icon, or the kind's symbol.
  @MainActor var icon: NSImage {
    switch self {
    case .conversation: GridItem.documentIcon
    case .libraryItem(let listed, _): listed.item.icon(points: RowGrid.settings.iconSize)
    default: GridItem.icon(file: file, symbol: kind.symbol)
    }
  }

  /// Whether the thing lists under the project at `path`: the project's own, and the configuration every project shares.
  func lists(in path: String) -> Bool {
    if case .config(_, let row) = self { return row.loads(in: path) }

    return projectPath == path
  }
}
