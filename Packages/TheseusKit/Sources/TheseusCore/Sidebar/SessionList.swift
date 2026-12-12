import ClaudeWorkspace
import Foundation

extension Session {
  /// The title, else the last prompt or the first, cut to one line.
  public var rowTitle: String {
    let named = (appTitle ?? customTitle).flatMap { $0.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces) }
    let line = named ?? (lastPrompt ?? firstPrompt)?.promptLines.first ?? ""
    return line.isEmpty ? String(localized: .conversationNew) : line
  }

  /// When anything last happened: the transcript's date on disk, or the newest turn of a live process.
  public var lastActive: Date { max(updatedAt, lastTurnStartedAt ?? .distantPast) }
}

/// A conversation that has written nothing and run no turn is still starting, so lists leave it out, and archived sessions unless asked.
@MainActor
public func listsSession(_ session: Session, archived: Bool) -> Bool { (session.transcriptFile != nil || !session.transcript.turns.isEmpty) && (archived || !session.isArchived) }

/// "Now", "12 min ago", "3:41 PM" earlier today, "Yesterday", then a short date.
public func updatedText(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
  let seconds = now.timeIntervalSince(date)

  if seconds < 60 { return String(localized: .dateNow) }

  if seconds < 3600 { return String(localized: .dateMinutesAgo(minutes: Int(seconds / 60))) }

  if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }

  if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return String(localized: .dateYesterday) }

  return date.formatted(date: .numeric, time: .omitted)
}

/// Sessions grouped by the calendar day they were last active. Sessions of one day must be next to each other, as a sort by date leaves them.
@MainActor
public func sessionsByDay(_ sessions: [Session], calendar: Calendar = .current) -> [(day: Date, sessions: [Session])] {
  var days: [(day: Date, sessions: [Session])] = []

  for session in sessions {
    let day = calendar.startOfDay(for: session.lastActive)

    if days.last?.day == day {
      days[days.count - 1].sessions.append(session)
    } else {
      days.append((day, [session]))
    }
  }

  return days
}

/// "Today", "Yesterday", then "Monday, November 23, 2026".
public func dayTitle(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
  if calendar.isDate(day, inSameDayAs: now) { return String(localized: .dateToday) }

  if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) { return String(localized: .dateYesterday) }

  return day.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
}
