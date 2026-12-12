import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore

enum SidebarStatus: Int, CaseIterable, Codable {
  case waiting, working, unread, idle

  var title: String { [String(localized: .sidebarStatusWaiting), String(localized: .sidebarStatusWorking), String(localized: .sidebarUnread), String(localized: .sidebarStatusIdle)][rawValue] }

  @MainActor
  init(_ session: Session) {
    if session.agent != nil {
      self = session.isAgentRunning ? .working : .idle
    } else if let owner = session.owner {
      if owner.status == "waiting" {
        self = .waiting
      } else {
        self = owner.isBusy ? .working : .idle
      }
    } else if let live = session.live, live.isRunning {
      if session.request != nil || live.state == .requiresAction {
        self = .waiting
      } else {
        self = live.state == .running ? .working : .idle
      }
    } else {
      self = .idle
    }

    if self == .idle && !session.isArchived && ranksUnread(session) { self = .unread }
  }
}

/// How a conversation window's sidebar lists and draws sessions. Pinned sessions always come first, and subsessions always nest under their parent, oldest first.
struct SidebarStyle: Codable, Equatable {
  enum Grouping: Int, CaseIterable, Codable {
    case none, date, status, topics

    var title: String { [String(localized: .sidebarGroupingNone), String(localized: .sidebarGroupingDate), String(localized: .sidebarGroupingStatus), String(localized: .sidebarGroupingTopics)][rawValue] }
  }

  enum Order: Int, CaseIterable, Codable {
    case attention, lastActive, created, title

    var title: String { [String(localized: .sidebarOrderAttention), String(localized: .sidebarOrderLastActive), String(localized: .sidebarOrderCreated), String(localized: .sidebarOrderTitle)][rawValue] }
  }

  /// The message ages the menus list, in hours; Custom… takes any other.
  static let messageAges = [1, 2, 4, 8, 24, 48]

  static func messageAgeTitle(_ hours: Int) -> String {
    if hours == 1 { return String(localized: .sidebarMessageAgeLastHour) }

    if hours == 24 { return String(localized: .sidebarMessageAgeLastDay) }

    if hours % 24 == 0 { return String(localized: .sidebarMessageAgeLastDays(days: hours / 24)) }

    return String(localized: .sidebarMessageAgeLastHours(hours: hours))
  }

  var grouping = Grouping.none
  var order = Order.attention
  var showsPrompt = true
  /// Lines of the last response, none to leave it out; rows that show it also get a bold title and separators.
  var responseLines = 2
  var showsArchived = false
  /// Hours since a session's last message, nil for any time.
  var messageAge: Int?

  /// One title per row, sized like Finder and Safari's sidebars.
  var titleOnly: Bool { !showsPrompt && responseLines == 0 }
  func textPoints(_ size: NSTableView.RowSizeStyle) -> Double { titleOnly ? sidebarMetrics(size).textPoints : 13 }
}

/// The text points and row height Finder and Safari give sidebar rows at `size`, a table's effective row size style, which follows the
/// sidebar size picked in System Settings > Appearance.
func sidebarMetrics(_ size: NSTableView.RowSizeStyle) -> (textPoints: Double, rowHeight: Double) {
  switch size {
  case .small: (11, 24)
  case .large: (15, 40)
  default: (13, 32)
  }
}

/// The list styles, kept in UserDefaults: the session sidebar's, which every window draws apart from its filters, the sessions
/// popover's own sort, grouping and filters, and the projects popover's.
@MainActor @Observable
final class SidebarSettings {
  static let shared = SidebarSettings()

  var style: SidebarStyle {
    didSet { storeSetting(style, "SidebarStyle") }
  }
  var pickerStyle: SidebarStyle {
    didSet { storeSetting(pickerStyle, "SessionPickerStyle") }
  }
  var showsFilterBar = UserDefaults.standard.object(forKey: "ShowsSidebarFilterBar") as? Bool ?? true {
    didSet { UserDefaults.standard.set(showsFilterBar, forKey: "ShowsSidebarFilterBar") }
  }
  /// Sessions marked read while on screen keep their unread rank until another session replaces them, or the sidebar loses focus if
  /// it opened them, or the app moves to the background.
  var readInView: Set<String> = []

  /// The sessions popover draws its rows as the sidebar does.
  var shownPickerStyle: SidebarStyle {
    var shown = pickerStyle
    shown.showsPrompt = style.showsPrompt
    shown.responseLines = style.responseLines
    return shown
  }

  private init() {
    style = storedSetting("SidebarStyle") ?? SidebarStyle()
    pickerStyle = storedSetting("SessionPickerStyle") ?? SidebarStyle()
  }
}

/// A setting saved as JSON under `key`, nil when there is none or it cannot be read.
func storedSetting<Value: Decodable>(_ key: String) -> Value? {
  guard let data = UserDefaults.standard.data(forKey: key) else { return nil }

  do {
    return try JSONDecoder().decode(Value.self, from: data)
  } catch {
    log.error("Saved setting \(key) unreadable, using the default: \(error)")
    return nil
  }
}

func storeSetting(_ value: some Encodable, _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key) }

/// A run of sidebar rows under an optional header.
struct SidebarSection {
  let title: String?
  let sessions: [Session]
}

struct SidebarLayout {
  let sections: [SidebarSection]
  let children: [ObjectIdentifier: [Session]]
}

/// Whether a session is unread or still has its unread rank.
@MainActor
private func ranksUnread(_ session: Session) -> Bool { session.isUnread || SidebarSettings.shared.readInView.contains(session.id) }

/// Attention orders sessions by status (waiting, running, unread, idle), each newest first.
@MainActor
func sidebarOrder(_ sessions: [Session], _ order: SidebarStyle.Order) -> [Session] {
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

/// The sessions a sidebar lists: any with a transcript or a turn, archived ones only when the style asks, and every waiting or running one.
/// With a message age or a `query`, only sessions that match it (by title or last prompt) list, and a matching subsession keeps its
/// eligible ancestors in the list. Pinned sessions and the subsessions of a session within the message age skip it, and a `query`
/// searches every session regardless of it. `topics` gives Topics its session topics by id; without it Topics groups as None. Under
/// Topics a `query` also matches topic names, listing every session in a matching topic.
@MainActor
func sidebarLayout(_ roots: [Session], style: SidebarStyle, query: String = "", now: Date, calendar: Calendar = .current, messageDate: (Session) -> Date? = { SidebarMessageDates.shared.date(for: $0) }, topics: (([Session]) -> [String: String])? = nil) -> SidebarLayout {
  var children: [ObjectIdentifier: [Session]] = [:]
  var groups: [ObjectIdentifier: SidebarStatus] = [:]
  let cutoff = query.isEmpty ? style.messageAge.map { now.addingTimeInterval(-Double($0) * 3600) } : nil
  let grouping = topics == nil && style.grouping == .topics ? .none : style.grouping
  let searchedTopics = grouping == .topics && !query.isEmpty ? topics?(roots.filter { listsSession($0, archived: style.showsArchived) }) ?? [:] : [:]

  func includes(_ session: Session, underRecent: Bool) -> Bool {
    let status = SidebarStatus(session)

    guard listsSession(session, archived: style.showsArchived) || status == .waiting || status == .working else { return false }

    let id = ObjectIdentifier(session)
    let recent = underRecent || session.isPinned || cutoff.map { start in messageDate(session).map { $0 >= start } ?? false } ?? true
    let shown = session.children.filter { includes($0, underRecent: recent) }.sorted { ($0.createdAt ?? $0.updatedAt) < ($1.createdAt ?? $1.updatedAt) }
    let found = query.isEmpty || session.rowTitle.localizedStandardContains(query) || session.lastPrompt?.localizedStandardContains(query) == true || searchedTopics[session.id]?.localizedStandardContains(query) == true
    let matches = recent && found

    if !matches {
      guard let childStatus = shown.compactMap({ groups[ObjectIdentifier($0)] }).min(by: { $0.rawValue < $1.rawValue }) else { return false }

      groups[id] = childStatus
    } else {
      groups[id] = status
    }

    if !shown.isEmpty { children[id] = shown }

    return true
  }

  let shown = sidebarOrder(roots.filter { includes($0, underRecent: false) }, style.order)
  let pinned = shown.filter(\.isPinned)
  let rest = shown.filter { !$0.isPinned }
  var sections = [SidebarSection(title: String(localized: .sidebarSectionPinned), sessions: pinned)]

  switch grouping {
  case .none:
    sections.append(SidebarSection(title: pinned.isEmpty ? nil : String(localized: .sidebarSessions), sessions: rest))
  case .date:
    let today = calendar.startOfDay(for: now)
    let hours = [1, 2, 4, 8]
    let starts = hours.map { now.addingTimeInterval(Double(-$0) * 3600) } + [today, calendar.date(byAdding: .day, value: -1, to: today) ?? today, calendar.date(byAdding: .day, value: -7, to: today) ?? today, .distantPast]
    let titles = hours.map(SidebarStyle.messageAgeTitle) + [String(localized: .dateToday), String(localized: .dateYesterday), String(localized: .sidebarSectionPreviousWeek), String(localized: .sidebarSectionOlder)]

    for (index, title) in titles.enumerated() {
      sections.append(SidebarSection(title: title, sessions: rest.filter { session in starts.firstIndex { session.lastActive >= $0 } == index }))
    }
  case .status:
    for status in SidebarStatus.allCases {
      sections.append(SidebarSection(title: status.title, sessions: rest.filter { groups[ObjectIdentifier($0)] == status }))
    }
  case .topics:
    // A topic named as a fixed section would share its header, so its sessions stay unsorted.
    let fixed = [String(localized: .sidebarSectionPinned), String(localized: .sidebarSectionUnsorted)]
    let known = (query.isEmpty ? topics?(rest) ?? [:] : searchedTopics).filter { !fixed.contains($0.value) }
    var names: [String] = []

    for session in rest {
      guard let name = known[session.id], !names.contains(name) else { continue }

      names.append(name)
    }

    for name in names {
      sections.append(SidebarSection(title: name, sessions: rest.filter { known[$0.id] == name }))
    }

    sections.append(SidebarSection(title: String(localized: .sidebarSectionUnsorted), sessions: rest.filter { known[$0.id] == nil }))
  }

  return SidebarLayout(sections: sections.filter { !$0.sessions.isEmpty }, children: children)
}

/// A project's conversations as a nested sidebar lists them under its row.
struct ProjectLayout {
  let project: URL
  let layout: SidebarLayout
}

/// Lays out each project's `roots` as `sidebarLayout` does, in the order given. While `query` holds text, a project with no match is
/// left out; otherwise every project lists, with or without conversations.
@MainActor
func projectLayouts(_ projects: [(project: URL, roots: [Session])], style: SidebarStyle, query: String = "", now: Date, calendar: Calendar = .current, messageDate: (Session) -> Date? = { SidebarMessageDates.shared.date(for: $0) }, topics: (([Session]) -> [String: String])? = nil) -> [ProjectLayout] {
  projects.compactMap { project in
    let layout = sidebarLayout(project.roots, style: style, query: query, now: now, calendar: calendar, messageDate: messageDate, topics: topics)

    guard query.isEmpty || !layout.sections.isEmpty else { return nil }

    return ProjectLayout(project: project.project, layout: layout)
  }
}
