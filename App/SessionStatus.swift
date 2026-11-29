import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// A session's state, what needs you first and what is closed last.
enum RowStatus {
  case waiting, failed, running, finished, closed
}

/// What a waiting session asks for, which decides the control that answers it.
enum RequestKind {
  case permission, question, plan

  init(_ request: PermissionRequest) {
    switch request.toolName {
    case "AskUserQuestion": self = .question
    case "ExitPlanMode": self = .plan
    default: self = .permission
    }
  }
}

extension Session {
  /// The oldest request the running process waits on.
  var request: PermissionRequest? { live?.isRunning == true ? live?.pendingPermissions.first : nil }

  /// Closed without a process; finished once a process, here or in another app, is up and idle; failed when the last turn failed or the process died.
  var rowStatus: RowStatus {
    if let owner {
      if owner.status == "waiting" { return .waiting }

      return owner.isBusy ? .running : .finished
    }

    guard let live else { return transcript.turns.last?.status == .failed ? .failed : .closed }

    if live.isRunning, request != nil || live.state == .requiresAction { return .waiting }

    if live.exit.map({ $0.failure != nil || ($0.code ?? 0) != 0 }) == true || transcript.turns.last?.status == .failed { return .failed }

    if live.isRunning, live.state == .running { return .running }

    return live.isRunning ? .finished : .closed
  }

  /// The request a waiting session asks, what a running one is doing, why a failed one stopped.
  /// A session another app has open says where it waits.
  var activityText: String {
    if let request {
      if RequestKind(request) == .question { return request.questions.first?.question ?? "Asking a question" }

      return requestSummary(request, projectName: project?.name ?? "")
    }

    if let owner, owner.status == "waiting" { return "Waiting in " + ownerName(entrypoint: owner.entrypoint) }

    guard let live else { return "" }

    switch rowStatus {
    case .waiting:
      return "Waiting for approval"
    case .running:
      return activityLine(summary: live.activity, isWaiting: false, transcript: transcript)
    case .failed:
      if let failure = live.exit?.failure { return failure }

      if let code = live.exit?.code, code != 0 { return "Exited with code \(code)" }

      return "The last turn failed"
    default:
      return ""
    }
  }

  /// Answers the open permission request, as its card's buttons would with the checkbox off.
  func answerPermission(allow: Bool) {
    guard let request, RequestKind(request) == .permission else { return }

    live?.respond(to: request, with: permissionDecision(for: request, allow: allow, always: false))
  }

  /// Answers the open request's only question with one of its options.
  func answerQuestion(_ label: String) {
    guard let request, let question = request.questions.first else { return }

    live?.respond(to: request, with: .answer([question.question: label], to: request))
  }

  /// What the session is doing or asks, else the first line of how its last turn closed, as plain text.
  var detailText: String {
    let activity = activityText

    guard activity.isEmpty, let closing else { return activity }

    let line = closing.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""
    return (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? line
  }

  /// "2 hr. ago", "Yesterday": when the session was last active.
  var lastActiveText: String {
    let relative = lastActive.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    return relative.prefix(1).capitalized + relative.dropFirst()
  }

  /// The title, else the first prompt, cut to one line.
  var rowTitle: String {
    let source = title ?? transcript.turns.lazy.compactMap { $0.prompt?.text }.first ?? ""
    let line = source.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces) ?? ""
    return line.isEmpty ? "New Conversation" : line
  }

  /// When anything last happened: the transcript's date on disk, or the newest turn of a live process.
  var lastActive: Date { max(updatedAt, transcript.turns.last?.startedAt ?? .distantPast) }
}

/// A conversation that has written nothing and run no turn is still starting, so lists leave it out, and archived sessions unless asked.
@MainActor
func listsSession(_ session: Session, archived: Bool) -> Bool { (session.transcriptFile != nil || !session.transcript.turns.isEmpty) && (archived || !session.isArchived) }

/// The start page's order: waiting sessions, then running ones, then unread ones, each newest first, then the rest newest first.
/// `leading` counts the first three groups.
@MainActor
func sessionListOrder(_ sessions: [Session]) -> (sessions: [Session], leading: Int) {
  let newest = sessions.sorted { $0.lastActive > $1.lastActive }
  let waiting = newest.filter { $0.rowStatus == .waiting }
  let running = newest.filter { $0.rowStatus == .running }
  let unread = newest.filter { $0.isUnread && !$0.isArchived && $0.rowStatus != .waiting && $0.rowStatus != .running }
  let listed = Set((waiting + running + unread).map(ObjectIdentifier.init))
  let recent = newest.filter { !listed.contains(ObjectIdentifier($0)) && listsSession($0, archived: false) }
  return (waiting + running + unread + recent, listed.count)
}

/// "Now", "12 min ago", "3:41 PM" earlier today, "Yesterday", then a short date.
func updatedText(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
  let seconds = now.timeIntervalSince(date)

  if seconds < 60 { return "Now" }

  if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }

  if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }

  if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }

  return date.formatted(date: .numeric, time: .omitted)
}

/// Sessions grouped by the calendar day they were last active. Sessions of one day must be next to each other, as a sort by date leaves them.
@MainActor
func sessionsByDay(_ sessions: [Session], calendar: Calendar = .current) -> [(day: Date, sessions: [Session])] {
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
func dayTitle(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
  if calendar.isDate(day, inSameDayAs: now) { return "Today" }

  if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }

  return day.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
}

/// A permission request in one line for a row, which offers Allow right beside it: a command names the command,
/// and anything else says what its card's title says.
func requestSummary(_ request: PermissionRequest, projectName: String) -> String {
  let prompt = PermissionPrompt(request, projectName: projectName)
  guard request.toolName == "Bash", case .code(let command) = prompt.body, !command.isEmpty else { return prompt.title }

  let line = command.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? command
  let shown = line.count > 80 ? line.prefix(79) + "\u{2026}" : line + (command.contains("\n") ? " \u{2026}" : "")
  return "Run \u{201C}\(shown)\u{201D}?"
}
