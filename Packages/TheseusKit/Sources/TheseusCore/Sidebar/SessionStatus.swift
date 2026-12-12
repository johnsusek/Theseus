import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// A session's state, what needs you first and what is closed last.
public enum RowStatus {
  case waiting, failed, running, finished, closed
}

public enum SessionActivityState {
  case waiting, working, idle
}

/// What a waiting session asks for, which decides the control that answers it.
public enum RequestKind {
  case permission, question, plan

  public init(_ request: PermissionRequest) {
    switch request.toolName {
    case "AskUserQuestion": self = .question
    case "ExitPlanMode": self = .plan
    default: self = .permission
    }
  }
}

extension Session {
  /// The oldest request the running process waits on.
  public var request: PermissionRequest? { live?.isRunning == true ? live?.pendingPermissions.first : nil }

  public var activityState: SessionActivityState {
    if agent != nil { return isAgentRunning ? .working : .idle }

    if let owner {
      if owner.status == "waiting" { return .waiting }

      return owner.isBusy ? .working : .idle
    }

    guard let live, live.isRunning else { return .idle }

    if request != nil || live.state == .requiresAction { return .waiting }

    return live.state == .running ? .working : .idle
  }

  /// Closed without a process; finished once a process, here or in another app, is up and idle; failed when the last turn failed or the process died.
  public var rowStatus: RowStatus {
    let activity = activityState

    if agent != nil {
      if activity == .working { return .running }

      return agentTask?.status == .failed ? .failed : .closed
    }

    if activity == .waiting { return .waiting }

    if owner != nil { return activity == .working ? .running : .finished }

    guard let live else { return lastTurnStatus == .failed ? .failed : .closed }

    if live.exit.map({ $0.failure != nil || ($0.code ?? 0) != 0 }) == true || lastTurnStatus == .failed { return .failed }

    if activity == .working { return .running }

    return live.isRunning ? .finished : .closed
  }

  /// The request a waiting session asks, what a running one is doing, why a failed one stopped.
  /// A session another app has open says where it waits.
  public var activityText: String {
    if let request {
      if RequestKind(request) == .question { return request.questions.first?.question ?? String(localized: .sessionAskingQuestion) }

      return requestSummary(request, projectName: project?.name ?? "")
    }

    if owner?.status == "waiting" { return String(localized: .sessionWaitingElsewhere) }

    // A running subagent says what its running call does, and one that did not finish says why, while its parent's transcript is read.
    if agent != nil {
      guard let task = agentTask, let transcript = agentRoot?.transcript, task.status != .completed else { return "" }

      if task.status == .failed { return String(localized: .statusFailed) }

      guard isAgentRunning else { return String(localized: .statusStopped) }

      let running = transcript.toolCalls.last { $0.parentToolUseId == task.id && $0.status == .running }
      return running.map { toolActivity($0.name, input: $0.input) } ?? String(localized: .agentThinking)
    }

    guard let live else { return "" }

    switch rowStatus {
    case .waiting:
      return String(localized: .activityWaitingForApproval)
    case .running:
      return activityLine(summary: live.activity, isWaiting: false, isStreaming: !live.streamingSnapshot.blocks.isEmpty, transcript: transcript)
    case .failed:
      if let failure = live.exit?.failure { return failure }

      if let code = live.exit?.code, code != 0 { return String(localized: .sessionExitCode(code: Int(code))) }

      return String(localized: .sessionLastTurnFailed)
    default:
      return ""
    }
  }

  /// Answers a permission request a row listed, as its card's buttons would with the checkbox off. One answered meanwhile is left as it is.
  public func answerPermission(_ request: PermissionRequest, allow: Bool) {
    guard RequestKind(request) == .permission else { return }

    live?.respond(to: request, with: permissionDecision(for: request, allow: allow, always: false))
  }

  /// Answers the only question of a request a row listed with one of its options.
  public func answerQuestion(_ request: PermissionRequest, _ label: String) {
    guard let question = request.questions.first else { return }

    live?.respond(to: request, with: .answer([question.question: label], to: request))
  }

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

/// Scratch sessions get Reveal in Finder and Move to Folder…, which have no use for a project's own folder.
@MainActor
public func areScratch(_ sessions: [Session]) -> Bool { !sessions.isEmpty && sessions.allSatisfy { $0.project?.isScratch == true } }

/// Move to Folder… takes one scratch session at a time: not mid-turn, not open in another app, and neither a subsession nor holding any.
@MainActor
public func canMoveToFolder(_ sessions: [Session]) -> Bool {
  guard sessions.count == 1, let session = sessions.first, areScratch(sessions) else { return false }

  return session.live.map { !$0.isRunning || $0.state == .idle } != false && session.owner == nil && session.parent == nil && session.children.isEmpty
}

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

/// A permission request in one line for a row, which offers Allow right beside it: a command names the command,
/// and anything else says what its card's title says.
public func requestSummary(_ request: PermissionRequest, projectName: String) -> String {
  let prompt = PermissionPrompt(request, projectName: projectName)
  guard request.toolName == "Bash", case .code(let command, _) = prompt.body, !command.isEmpty else { return prompt.title }

  let line = command.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? command
  let shown = line.count > 80 ? line.prefix(79) + "\u{2026}" : line + (command.contains("\n") ? " \u{2026}" : "")
  return String(localized: .sessionRunCommand(command: String(shown)))
}
