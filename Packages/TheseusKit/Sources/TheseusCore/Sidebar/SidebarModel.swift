import ClaudeWorkspace
import Foundation
import Observation
import TheseusStorage

/// Where a session stands for the sidebar, in the order Attention sorts by: waiting on the user, running, unread, then idle.
public enum SidebarStatus: Int, CaseIterable, Codable, Sendable {
  case waiting, working, unread, idle

  /// The localized name, as a status group's header shows it.
  public var title: String {
    switch self {
    case .waiting: String(localized: .sidebarStatusWaiting)
    case .working: String(localized: .sidebarStatusWorking)
    case .unread: String(localized: .sidebarUnread)
    case .idle: String(localized: .sidebarStatusIdle)
    }
  }

  /// Made from the session's `state`; a session read while on screen keeps its unread rank, as `readInView` says.
  @MainActor
  public init(_ session: Session) {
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
public struct ConversationFilter: Codable, Equatable, Sendable {
  /// Whether the filter is on; off, it keeps every conversation.
  public var isOn = false
  /// The checked statuses.
  public var statuses: Set<SidebarStatus> = [.waiting, .unread]
  /// Whether Pinned is checked.
  public var keepsPinned = false

  public init() {}

  /// Whether the filter lists `session`.
  @MainActor
  public func keeps(_ session: Session) -> Bool { !isOn || statuses.contains(SidebarStatus(session)) || (keepsPinned && session.isPinned) }
}

/// How a project window's sidebar lists and draws sessions. Pinned sessions always come first, and subsessions always nest under their parent, oldest first.
public struct SidebarStyle: Codable, Equatable, Sendable {
  /// How the sidebar splits sessions into sections.
  public enum Grouping: Int, CaseIterable, Codable, Sendable {
    case none, date, status

    /// The localized name.
    public var title: String {
      switch self {
      case .none: String(localized: .sidebarGroupingNone)
      case .date: String(localized: .sidebarGroupingDate)
      case .status: String(localized: .sidebarGroupingStatus)
      }
    }
  }

  /// How the sidebar sorts sessions within a section.
  public enum Order: Int, CaseIterable, Codable, Sendable {
    case attention, lastActive, created, title

    /// The localized name.
    public var title: String {
      switch self {
      case .attention: String(localized: .sidebarOrderAttention)
      case .lastActive: String(localized: .sidebarOrderLastActive)
      case .created: String(localized: .sidebarOrderCreated)
      case .title: String(localized: .sidebarOrderTitle)
      }
    }
  }

  /// The style a new window starts with.
  public static let standard = SidebarStyle()

  public var grouping = Grouping.none
  public var order = Order.attention
  /// Whether a row shows the conversation's last prompt.
  public var showsPrompt = true
  /// Lines of the last response, none to leave it out; rows that show it also get a bold title and separators.
  public var responseLines = 2
  /// A line under a row for what its conversation left open.
  public var showsStatus = true

  /// One title per row, sized like Finder and Safari's sidebars.
  public var titleOnly: Bool { !showsPrompt && responseLines == 0 }
  /// A title-only row stays one line, so it has no status line.
  public var hasStatusLine: Bool { showsStatus && !titleOnly }
}

extension SidebarStyle {
  /// Every field reads its default here, so a style saved before a field existed keeps the rest.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init()
    grouping = try container.decode(.grouping, else: grouping)
    order = try container.decode(.order, else: order)
    showsPrompt = try container.decode(.showsPrompt, else: showsPrompt)
    responseLines = try container.decode(.responseLines, else: responseLines)
    showsStatus = try container.decode(.showsStatus, else: showsStatus)
  }
}

/// What every window's sidebar shares: the lists hidden from the picker, and the sessions read while on screen.
@MainActor @Observable
public final class SidebarSettings {
  /// The one instance the app uses.
  public static let shared = SidebarSettings()

  /// The sidebar lists left out of the picker and the View menu, by key, in every window.
  public var hiddenLists = Set(AppSettings.shared.read(.sidebarHiddenLists) ?? [String]()) {
    didSet { AppSettings.shared.write(hiddenLists.sorted(), .sidebarHiddenLists) }
  }
  /// Sessions marked read while on screen keep their unread rank until another session replaces them, or the sidebar loses focus if
  /// it opened them, or the app moves to the background.
  public var readInView: Set<String> = []

  private init() {}
}

/// A run of sidebar rows under an optional header, or a folder's sessions under the folder's row.
public struct SidebarSection {
  /// The header over ungrouped sessions when other sections sit above them.
  public static var sessionsTitle: LocalizedStringResource { .sidebarSessions }
  /// The header over archived sessions.
  public static var archiveTitle: LocalizedStringResource { .sidebarSectionArchive }
  /// The header over pinned sessions.
  public static var pinnedTitle: LocalizedStringResource { .sidebarSectionPinned }
  /// The header over folders.
  public static var foldersTitle: LocalizedStringResource { .sidebarSectionFolders }
  /// The header, or nil for a run of rows with none.
  public let title: String?
  /// The top-level sessions in the section, in list order.
  public let sessions: [Session]
  /// The folder the section shows, or nil for an ordinary section.
  public var folder: SessionFolder?
}

/// What a sidebar lists: its sections, and the subsessions nested under each listed session.
public struct SidebarLayout {
  public let sections: [SidebarSection]
  /// The listed subsessions of each session that has any, oldest first.
  public let children: [ObjectIdentifier: [Session]]

  /// Every listed session followed by its descendants, independent of which rows are expanded.
  public var orderedSessions: [Session] {
    func flatten(_ sessions: [Session]) -> [Session] {
      sessions.flatMap { session in [session] + flatten(children[ObjectIdentifier(session)] ?? []) }
    }

    return flatten(sections.flatMap(\.sessions))
  }
}

/// `items` under the stretch of time their `date` falls in, newest stretch first, each keeping the items' order and none left empty: the
/// last hour, 2, 4 and 8 hours when `byHour`, then today, yesterday, the previous week and older.
public func dateSections<Item>(_ items: [Item], date: (Item) -> Date, byHour: Bool, now: Date = .now, calendar: Calendar = .current) -> [(title: String, items: [Item])] {
  let today = calendar.startOfDay(for: now)
  let hours = byHour ? [1, 2, 4, 8] : []
  let starts = hours.map { now.addingTimeInterval(Double(-$0) * 3600) } + [today, calendar.date(byAdding: .day, value: -1, to: today) ?? today, calendar.date(byAdding: .day, value: -7, to: today) ?? today, .distantPast]
  let hourTitles = hours.map { $0 == 1 ? String(localized: .sidebarSectionLastHour) : String(localized: .sidebarSectionLastHours(hours: $0)) }
  let titles = hourTitles + [String(localized: .dateToday), String(localized: .dateYesterday), String(localized: .sidebarSectionPreviousWeek), String(localized: .sidebarSectionOlder)]
  var members = Array(repeating: [Item](), count: starts.count)

  for item in items {
    guard let index = starts.firstIndex(where: { date(item) >= $0 }) else { continue }

    members[index].append(item)
  }

  return zip(titles, members).filter { !$0.1.isEmpty }.map { (title: $0.0, items: $0.1) }
}

/// Attention orders sessions by status (waiting, running, unread, idle), each newest first.
@MainActor
public func sidebarOrder(_ sessions: [Session], _ order: SidebarStyle.Order) -> [Session] {
  switch order {
  case .attention:
    let keyed = sessions.map { (session: $0, rank: SidebarStatus($0).rawValue, active: $0.lastActive) }
    return keyed.sorted { ($0.rank, $1.active) < ($1.rank, $0.active) }.map(\.session)
  case .lastActive:
    return sessions.sorted { $0.lastActive > $1.lastActive }
  case .created:
    return sessions.sorted { ($0.createdAt ?? $0.updatedAt) > ($1.createdAt ?? $1.updatedAt) }
  case .title:
    let keyed = sessions.map { (session: $0, title: $0.rowTitle) }
    return keyed.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.map(\.session)
  }
}

/// The sessions a sidebar lists: any with a transcript or a turn, the window's `drafts` that have neither yet, and every waiting or
/// running one. Archived sessions list last, under their own header, subsessions archived apart from their parent among them. With a `query` or a `filter` on, only sessions that match the query (by title or last prompt) and that the filter keeps list, and a matching subsession keeps its eligible ancestors in the list.
/// `folders` follow Pinned, by name, each holding its unpinned sessions; the grouping splits only the sessions outside them. Empty
/// folders list too, except while a query or the filter is on.
@MainActor
public func sidebarLayout(_ roots: [Session], folders: [SessionFolder] = [], drafts: [Session] = [], style: SidebarStyle, query: String = "", filter: ConversationFilter = ConversationFilter(), now: Date, calendar: Calendar = .current) -> SidebarLayout {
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

