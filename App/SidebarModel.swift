import ClaudeWorkspace
import Foundation
import Observation

enum SidebarStatus: Int, CaseIterable, Codable {
  case waiting, working, idle

  var title: String { ["Waiting", "Working", "Idle"][rawValue] }

  @MainActor
  init(_ session: Session) {
    if let owner = session.owner {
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
  }
}

/// How a conversation window's sidebar lists and draws sessions. Pinned sessions always come first, and subsessions always nest under their parent.
struct SidebarStyle: Codable, Equatable {
  enum Grouping: Int, CaseIterable, Codable {
    case none, date, status

    var title: String { ["None", "Date", "Status"][rawValue] }
  }

  enum Order: Int, CaseIterable, Codable {
    case attention, lastActive, created, title

    var title: String { ["Attention", "Last Active", "Created", "Title"][rawValue] }
  }

  /// The message ages the menus list, in hours; Custom… takes any other.
  static let messageAges = [1, 2, 4, 8, 24, 48]

  static func messageAgeTitle(_ hours: Int) -> String {
    if hours == 1 { return "Last Hour" }

    if hours == 24 { return "Last Day" }

    if hours % 24 == 0 { return "Last \(hours / 24) Days" }

    return "Last \(hours) Hours"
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
  var textPoints: Double { titleOnly ? systemSidebar.textPoints : 13 }
}

/// The text points and row height Finder and Safari give sidebar rows at the sidebar size picked in System Settings > Appearance.
var systemSidebar: (textPoints: Double, rowHeight: Double) {
  switch UserDefaults.standard.integer(forKey: "NSTableViewDefaultSizeMode") {
  case 1: (11, 24)
  case 3: (15, 40)
  default: (13, 32)
  }
}

/// The sidebar style every window draws, kept in UserDefaults.
@MainActor @Observable
final class SidebarSettings {
  static let shared = SidebarSettings()
  private static let key = "SidebarStyle"

  var style: SidebarStyle {
    didSet { UserDefaults.standard.set(try? JSONEncoder().encode(style), forKey: Self.key) }
  }
  /// Ids of sessions read on screen since the app last became active. They keep an unread session's place, so a row does not move
  /// when it is picked; the lists reorder while the app is in the background.
  var readInView: Set<String> = []

  private init() {
    guard let data = UserDefaults.standard.data(forKey: Self.key) else {
      style = SidebarStyle()
      return
    }

    do {
      style = try JSONDecoder().decode(SidebarStyle.self, from: data)
    } catch {
      log.error("Saved sidebar style unreadable, using the default: \(error)")
      style = SidebarStyle()
    }
  }
}

/// A run of sidebar rows under an optional header.
struct SidebarSection {
  let title: String?
  let sessions: [Session]
}

struct SidebarLayout {
  let sections: [SidebarSection]
  let children: [ObjectIdentifier: [Session]]
}

/// The sessions a sidebar lists: any with a transcript or a turn, archived ones only when the style asks, and every waiting or running one.
@MainActor
func sidebarShows(_ session: Session, style: SidebarStyle, now: Date) -> Bool {
  var query = ProjectsQuery()
  query.showsArchived = style.showsArchived
  return query.shows(session, now: now) || SidebarStatus(session) != .idle
}

/// Whether a session sorts as unread: it is, or it was until it was read on screen.
@MainActor
private func ranksUnread(_ session: Session) -> Bool { session.isUnread || SidebarSettings.shared.readInView.contains(session.id) }

/// Attention puts waiting sessions first, then running, then unread, each newest first, then the rest newest first.
@MainActor
func sidebarOrder(_ sessions: [Session], _ order: SidebarStyle.Order) -> [Session] {
  switch order {
  case .attention:
    let rank = { (session: Session) in
      switch SidebarStatus(session) {
      case .waiting: return 0
      case .working: return 1
      case .idle: return ranksUnread(session) && !session.isArchived ? 2 : 3
      }
    }
    return sessions.sorted { (rank($0), $1.lastActive) < (rank($1), $0.lastActive) }
  case .lastActive:
    return sessions.sorted { $0.lastActive > $1.lastActive }
  case .created:
    return sessions.sorted { ($0.createdAt ?? $0.updatedAt) > ($1.createdAt ?? $1.updatedAt) }
  case .title:
    return sessions.sorted { $0.rowTitle.localizedStandardCompare($1.rowTitle) == .orderedAscending }
  }
}

/// A matching subsession keeps its eligible ancestors in the list.
@MainActor
func sidebarLayout(_ roots: [Session], style: SidebarStyle, now: Date, calendar: Calendar = .current, messageDate: (Session) -> Date? = { SidebarMessageDates.shared.date(for: $0) }) -> SidebarLayout {
  var children: [ObjectIdentifier: [Session]] = [:]
  var groups: [ObjectIdentifier: SidebarStatus] = [:]
  let cutoff = style.messageAge.map { now.addingTimeInterval(-Double($0) * 3600) }

  func includes(_ session: Session) -> Bool {
    guard sidebarShows(session, style: style, now: now) else { return false }

    let id = ObjectIdentifier(session)
    let status = SidebarStatus(session)
    let shown = sidebarOrder(session.children.filter(includes), style.order)
    let matches = cutoff.map { start in messageDate(session).map { $0 >= start } ?? false } ?? true

    if !matches {
      guard let childStatus = shown.compactMap({ groups[ObjectIdentifier($0)] }).min(by: { $0.rawValue < $1.rawValue }) else { return false }

      groups[id] = childStatus
    } else {
      groups[id] = status
    }

    if !shown.isEmpty { children[id] = shown }

    return true
  }

  let shown = sidebarOrder(roots.filter(includes), style.order)
  let pinned = shown.filter(\.isPinned)
  let rest = shown.filter { !$0.isPinned }
  var sections = [SidebarSection(title: "Pinned", sessions: pinned)]

  switch style.grouping {
  case .none:
    sections.append(SidebarSection(title: pinned.isEmpty ? nil : "Sessions", sessions: rest))
  case .date:
    let today = calendar.startOfDay(for: now)
    let starts = [today, calendar.date(byAdding: .day, value: -1, to: today) ?? today, calendar.date(byAdding: .day, value: -7, to: today) ?? today, .distantPast]
    let titles = ["Today", "Yesterday", "Previous 7 Days", "Older"]

    for (index, title) in titles.enumerated() {
      sections.append(SidebarSection(title: title, sessions: rest.filter { session in starts.firstIndex { session.lastActive >= $0 } == index }))
    }
  case .status:
    for status in SidebarStatus.allCases {
      sections.append(SidebarSection(title: status.title, sessions: rest.filter { groups[ObjectIdentifier($0)] == status }))
    }
  }

  return SidebarLayout(sections: sections.filter { !$0.sessions.isEmpty }, children: children)
}

