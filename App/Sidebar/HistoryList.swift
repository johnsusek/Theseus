import ClaudeWorkspace
import Foundation

/// What the History menu lists: the projects last active, the newest sessions of every project, and the sessions before those from
/// the last week, by day.
struct HistoryListing {
  static let projectCount = 5
  static let sessionCount = 10
  static let dayCount = 7

  let projects: [ProjectEntry]
  let recent: [Session]
  let days: [(day: Date, sessions: [Session])]
}

/// Projects list newest first, those without sessions and those whose folder is gone left out, unless a window shows them or they
/// are Scratch. Sessions list newest first, without subagents, archived sessions and conversations still starting.
@MainActor
func historyListing(_ projects: [Project], open: [URL], scratch: URL, now: Date, calendar: Calendar = .current, exists: (URL) -> Bool) -> HistoryListing {
  let openPaths = Set(open.map(\.standardizedFileURL.path))
  let entries = projects.map { project in
    let path = project.path.standardizedFileURL.path
    return projectEntry(path, project: project, isOpen: openPaths.contains(path), scratch: scratch)
  }
  let active = entries.filter { $0.lastActive > .distantPast }.sorted { ($1.lastActive, $0.name) < ($0.lastActive, $1.name) }
  var listed: [ProjectEntry] = []

  // Stops asking whether folders exist once the list is full.
  for entry in active where listed.count < HistoryListing.projectCount {
    if entry.isOpen || entry.path.path == scratch.path || exists(entry.path) { listed.append(entry) }
  }

  let sessions = projects.flatMap(\.sessions).filter { $0.agent == nil && listsSession($0, archived: false) }.sorted { $0.lastActive > $1.lastActive }
  let firstDay = calendar.date(byAdding: .day, value: 1 - HistoryListing.dayCount, to: calendar.startOfDay(for: now)) ?? now
  let earlier = sessions.dropFirst(HistoryListing.sessionCount).prefix { $0.lastActive >= firstDay }

  return HistoryListing(projects: listed, recent: Array(sessions.prefix(HistoryListing.sessionCount)), days: sessionsByDay(Array(earlier), calendar: calendar))
}

/// "Earlier Today", since the menu lists the day's newest sessions above its submenu, "Yesterday", then "Thursday, December 3".
func historyDayTitle(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
  if calendar.isDate(day, inSameDayAs: now) { return String(localized: .menuHistoryEarlierToday) }

  if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) { return String(localized: .dateYesterday) }

  return day.formatted(.dateTime.weekday(.wide).month(.wide).day())
}
