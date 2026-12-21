import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore
import TheseusStorage

package enum SidebarStatus: Int, CaseIterable, Codable {
  case waiting, working, unread, idle

  package var title: String {
    switch self {
    case .waiting: String(localized: .Components.sidebarStatusWaiting)
    case .working: String(localized: .Components.sidebarStatusWorking)
    case .unread: String(localized: .Components.sidebarUnread)
    case .idle: String(localized: .Components.sidebarStatusIdle)
    }
  }

  /// Made from the session's `state`; a session read while on screen keeps its unread rank, as `readInView` says.
  @MainActor
  package init(_ session: Session) {
    let state = session.state

    switch state.activity {
    case .waiting: self = .waiting
    case .working: self = .working
    case .idle:
      let unread = !state.isArchived && (state.isUnread || SidebarSettings.shared.readInView.contains(session.id))
      self = unread ? .unread : .idle
    }
  }
}

/// The conversations the filter keeps while it is on: any with a checked status, and pinned ones when Pinned is checked. The Projects
/// window and each project window's sidebar have their own.
package struct ConversationFilter: Codable, Equatable {
  package var isOn = false
  package var statuses: Set<SidebarStatus> = [.waiting, .unread]
  package var keepsPinned = false

  package init() {}

  @MainActor
  package func keeps(_ session: Session) -> Bool { !isOn || statuses.contains(SidebarStatus(session)) || (keepsPinned && session.isPinned) }
}

/// How a conversation window's sidebar lists and draws sessions. Pinned sessions always come first, and subsessions always nest under their parent, oldest first.
package struct SidebarStyle: Codable, Equatable {
  package enum Grouping: Int, CaseIterable, Codable {
    case none, date, status

    package var title: String {
      switch self {
      case .none: String(localized: .Components.sidebarGroupingNone)
      case .date: String(localized: .Components.sidebarGroupingDate)
      case .status: String(localized: .Components.sidebarGroupingStatus)
      }
    }
  }

  package enum Order: Int, CaseIterable, Codable {
    case attention, lastActive, created, title

    package var title: String {
      switch self {
      case .attention: String(localized: .Components.sidebarOrderAttention)
      case .lastActive: String(localized: .Components.sidebarOrderLastActive)
      case .created: String(localized: .Components.sidebarOrderCreated)
      case .title: String(localized: .Components.sidebarOrderTitle)
      }
    }
  }

  package static let standard = SidebarStyle()

  package var grouping = Grouping.none
  package var order = Order.attention
  package var showsPrompt = true
  /// Lines of the last response, none to leave it out; rows that show it also get a bold title and separators.
  package var responseLines = 2
  /// A line under a row for what its conversation left open.
  package var showsStatus = true

  /// One title per row, sized like Finder and Safari's sidebars.
  package var titleOnly: Bool { !showsPrompt && responseLines == 0 }
  /// A title-only row stays one line, so it has no status line.
  package var hasStatusLine: Bool { showsStatus && !titleOnly }
  package func textPoints(_ size: NSTableView.RowSizeStyle) -> Double { titleOnly ? sidebarMetrics(size).textPoints : 13 }
}

/// The text points and row height Finder and Safari give sidebar rows at `size`, a table's effective row size style, which follows the
/// sidebar size picked in System Settings > Appearance.
package func sidebarMetrics(_ size: NSTableView.RowSizeStyle) -> (textPoints: Double, rowHeight: Double) {
  switch size {
  case .small: (11, 24)
  case .large: (15, 40)
  default: (13, 32)
  }
}

/// The session sidebar's style, kept in UserDefaults, which every window draws apart from its filters.
@MainActor @Observable
package final class SidebarSettings {
  package static let shared = SidebarSettings()

  package var style = AppSettings.shared.read(.sidebarStyle) ?? SidebarStyle() {
    didSet { AppSettings.shared.write(style, .sidebarStyle) }
  }
  package var showsFilterBar = AppSettings.shared.read(.showsSidebarFilterBar) ?? true {
    didSet { AppSettings.shared.write(showsFilterBar, .showsSidebarFilterBar) }
  }
  /// The sidebar lists left out of the picker and the View menu, by key, in every window.
  package var hiddenLists = Set(AppSettings.shared.read(.sidebarHiddenLists) ?? [String]()) {
    didSet { AppSettings.shared.write(hiddenLists.sorted(), .sidebarHiddenLists) }
  }
  /// Sessions marked read while on screen keep their unread rank until another session replaces them, or the sidebar loses focus if
  /// it opened them, or the app moves to the background.
  package var readInView: Set<String> = []

  private init() {}
}

/// A run of sidebar rows under an optional header, or a folder's sessions under the folder's row.
package struct SidebarSection {
  package static var sessionsTitle: LocalizedStringResource { .Components.sidebarSessions }
  package static var archiveTitle: LocalizedStringResource { .Components.sidebarSectionArchive }
  package static var pinnedTitle: LocalizedStringResource { .Components.sidebarSectionPinned }
  package static var foldersTitle: LocalizedStringResource { .Components.sidebarSectionFolders }
  package let title: String?
  package let sessions: [Session]
  package var folder: SessionFolder?
}

package struct SidebarLayout {
  package let sections: [SidebarSection]
  package let children: [ObjectIdentifier: [Session]]

  /// Every listed session followed by its descendants, independent of which rows are expanded.
  package var orderedSessions: [Session] {
    func flatten(_ sessions: [Session]) -> [Session] {
      sessions.flatMap { session in [session] + flatten(children[ObjectIdentifier(session)] ?? []) }
    }

    return flatten(sections.flatMap(\.sessions))
  }
}

/// `items` under the stretch of time their `date` falls in, newest stretch first, each keeping the items' order and none left empty: the
/// last hour, 2, 4 and 8 hours when `byHour`, then today, yesterday, the previous week and older.
package func dateSections<Item>(_ items: [Item], date: (Item) -> Date, byHour: Bool, now: Date = .now, calendar: Calendar = .current) -> [(title: String, items: [Item])] {
  let today = calendar.startOfDay(for: now)
  let hours = byHour ? [1, 2, 4, 8] : []
  let starts = hours.map { now.addingTimeInterval(Double(-$0) * 3600) } + [today, calendar.date(byAdding: .day, value: -1, to: today) ?? today, calendar.date(byAdding: .day, value: -7, to: today) ?? today, .distantPast]
  let hourTitles = hours.map { $0 == 1 ? String(localized: .Components.sidebarSectionLastHour) : String(localized: .Components.sidebarSectionLastHours(hours: $0)) }
  let titles = hourTitles + [String(localized: .Components.dateToday), String(localized: .Components.dateYesterday), String(localized: .Components.sidebarSectionPreviousWeek), String(localized: .Components.sidebarSectionOlder)]
  var members = Array(repeating: [Item](), count: starts.count)

  for item in items {
    guard let index = starts.firstIndex(where: { date(item) >= $0 }) else { continue }

    members[index].append(item)
  }

  return zip(titles, members).filter { !$0.1.isEmpty }.map { (title: $0.0, items: $0.1) }
}

/// Attention orders sessions by status (waiting, running, unread, idle), each newest first.
@MainActor
package func sidebarOrder(_ sessions: [Session], _ order: SidebarStyle.Order) -> [Session] {
  switch order {
  case .attention:
    let rank = { (session: Session) in SidebarStatus(session).rawValue }
    return sessions.sorted { (rank($0), $1.lastActive) < (rank($1), $0.lastActive) }
  case .lastActive:
    return sessions.sorted { $0.lastActive > $1.lastActive }
  case .created:
    return sessions.sorted { ($0.createdAt ?? $0.updatedAt) > ($1.createdAt ?? $1.updatedAt) }
  case .title:
    return sessions.sorted { $0.rowTitle.localizedStandardCompare($1.rowTitle) == .orderedAscending }
  }
}

/// The sessions a sidebar lists: any with a transcript or a turn, the window's `drafts` that have neither yet, and every waiting or
/// running one. Archived sessions list last, under their own header, subsessions archived apart from their parent among them. With a `query` or a `filter` on, only sessions that match the query (by title or last prompt) and that the filter keeps list, and a matching subsession keeps its eligible ancestors in the list.
/// `folders` follow Pinned, by name, each holding its unpinned sessions; the grouping splits only the sessions outside them. Empty
/// folders list too, except while a query or the filter is on.
@MainActor
package func sidebarLayout(_ roots: [Session], folders: [SessionFolder] = [], drafts: [Session] = [], style: SidebarStyle, query: String = "", filter: ConversationFilter = ConversationFilter(), now: Date, calendar: Calendar = .current) -> SidebarLayout {
  var children: [ObjectIdentifier: [Session]] = [:]
  var groups: [ObjectIdentifier: SidebarStatus] = [:]
  // Subsessions archived on their own, which leave their unarchived parent for the Archive section.
  var strays: [Session] = []

  func includes(_ session: Session) -> Bool {
    let status = SidebarStatus(session)

    guard listsSession(session, archived: true) || drafts.contains(where: { $0 === session }) || status == .waiting || status == .working else { return false }

    let id = ObjectIdentifier(session)
    let nested = session.isArchived ? session.children : session.children.filter { !$0.isArchived }

    if !session.isArchived { strays += session.children.filter(\.isArchived) }

    let shown = nested.filter(includes).sorted { ($0.createdAt ?? $0.updatedAt) < ($1.createdAt ?? $1.updatedAt) }
    let matches = query.isEmpty || session.rowTitle.localizedStandardContains(query) || session.lastPrompt?.localizedStandardContains(query) == true
    let found = matches && filter.keeps(session)

    if !found {
      guard let childStatus = shown.compactMap({ groups[ObjectIdentifier($0)] }).min(by: { $0.rawValue < $1.rawValue }) else { return false }

      groups[id] = childStatus
    } else {
      groups[id] = status
    }

    if !shown.isEmpty { children[id] = shown }

    return true
  }

  let listed = sidebarOrder(roots.filter(includes), style.order)
  let archived = sidebarOrder(listed.filter(\.isArchived) + strays.filter(includes), style.order)
  let shown = listed.filter { !$0.isArchived }
  let pinned = shown.filter(\.isPinned)
  let filed = Set(folders.map(\.id))
  let unpinned = shown.filter { !$0.isPinned }
  let rest = unpinned.filter { $0.folderId.map(filed.contains) != true }
  let named = folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  let folderSections = named.map { folder in SidebarSection(title: folder.name, sessions: unpinned.filter { $0.folderId == folder.id }, folder: folder) }
  let listedFolders = folderSections.filter { (query.isEmpty && !filter.isOn) || !$0.sessions.isEmpty }
  var sections = [SidebarSection(title: String(localized: SidebarSection.pinnedTitle), sessions: pinned)] + listedFolders

  switch style.grouping {
  case .none:
    let hasHeadersAbove = !pinned.isEmpty || !listedFolders.isEmpty
    sections.append(SidebarSection(title: hasHeadersAbove ? String(localized: SidebarSection.sessionsTitle) : nil, sessions: rest))
  case .date:
    sections += dateSections(rest, date: \.lastActive, byHour: true, now: now, calendar: calendar).map { SidebarSection(title: $0.title, sessions: $0.items) }
  case .status:
    for status in SidebarStatus.allCases {
      sections.append(SidebarSection(title: status.title, sessions: rest.filter { groups[ObjectIdentifier($0)] == status }))
    }
  }

  sections.append(SidebarSection(title: String(localized: SidebarSection.archiveTitle), sessions: archived))
  return SidebarLayout(sections: sections.filter { !$0.sessions.isEmpty || $0.folder != nil }, children: children)
}

