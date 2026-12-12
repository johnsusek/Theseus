import ClaudeWorkspace
import Foundation

/// What the History menu lists: the projects last active, the newest sessions of every project, and the sessions before those from
/// the last week, by day.
public struct HistoryListing {
  public static let projectCount = 10
  public static let sessionCount = 20
  public static let dayCount = 7

  public let projects: [ProjectEntry]
  public let recent: [Session]
  public let days: [(day: Date, sessions: [Session])]
}

/// Projects list newest first, Scratch, the root folder, those without sessions and those whose folder is gone left out, unless a
/// window shows them. A session started at `/`, such as by a launch agent, belongs to no project.
/// Sessions list newest first, without subagents, archived sessions and conversations still starting.
@MainActor
public func historyListing(_ projects: [Project], open: [URL], now: Date, calendar: Calendar = .current, exists: (URL) -> Bool) -> HistoryListing {
  let openPaths = Set(open.map(\.standardizedFileURL.path))
  let entries = projects.filter { !$0.isScratch && $0.path.standardizedFileURL.path != "/" }.map { project in
    let path = project.path.standardizedFileURL.path
    return projectEntry(path, project: project, isOpen: openPaths.contains(path))
  }
  let active = entries.filter { $0.lastActive > .distantPast }.sorted { ($1.lastActive, $0.name) < ($0.lastActive, $1.name) }
  var listed: [ProjectEntry] = []

  // Stops asking whether folders exist once the list is full.
  for entry in active where listed.count < HistoryListing.projectCount {
    if entry.isOpen || exists(entry.path) { listed.append(entry) }
  }

  let sessions = historySessions(projects)
  let firstDay = calendar.date(byAdding: .day, value: 1 - HistoryListing.dayCount, to: calendar.startOfDay(for: now)) ?? now
  let earlier = sessions.dropFirst(HistoryListing.sessionCount).prefix { $0.lastActive >= firstDay }

  return HistoryListing(projects: listed, recent: Array(sessions.prefix(HistoryListing.sessionCount)), days: sessionsByDay(Array(earlier), calendar: calendar))
}

/// The History menu's search: the newest sessions whose title or project name contains it.
@MainActor
public func historySearch(_ projects: [Project], search: String, projectName: (Session) -> String) -> [Session] {
  Array(historySessions(projects).filter { matchesHistorySearch($0, search, projectName: projectName($0)) }.prefix(HistoryListing.sessionCount))
}

/// Whether the History page and menu list a session for a search: an empty one lists every session.
@MainActor
public func matchesHistorySearch(_ session: Session, _ search: String, projectName: String) -> Bool {
  search.isEmpty || session.rowTitle.localizedCaseInsensitiveContains(search) || projectName.localizedCaseInsensitiveContains(search)
}

/// Every project's sessions newest first, without subagents, archived sessions and conversations still starting.
@MainActor
private func historySessions(_ projects: [Project]) -> [Session] {
  projects.flatMap(\.sessions).filter { $0.agent == nil && listsSession($0, archived: false) }.sorted { $0.lastActive > $1.lastActive }
}

/// "Earlier Today", since the menu lists the day's newest sessions above its submenu, "Yesterday", then "Thursday, December 3".
public func historyDayTitle(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
  if calendar.isDate(day, inSameDayAs: now) { return String(localized: .menuHistoryEarlierToday) }

  if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) { return String(localized: .dateYesterday) }

  return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
}
