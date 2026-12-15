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

extension LiveSession {
  fileprivate var hasTurnActivity: Bool { state != .idle }
  fileprivate var isWaitingForInput: Bool { !pendingPermissions.isEmpty || state == .requiresAction }
}

extension SessionOwner {
  fileprivate var isWaitingForInput: Bool { status == "waiting" }
}

extension Session {
  /// An owner can remain busy with background agents after the displayed turn ends.
  public var isBusyInConversation: Bool {
    live?.hasTurnActivity == true || (owner?.isBusy == true && transcript.turns.last?.status == .running) || isAgentRunning
  }

  public var isWaitingInConversation: Bool { live?.isWaitingForInput == true || owner?.isWaitingForInput == true }

  /// The session tools report busy owners and running local processes with an active turn.
  public var isWorkingForTools: Bool { live.map { $0.isRunning && $0.hasTurnActivity } == true || owner?.isBusy == true || isAgentRunning }

  public var shouldStayAwake: Bool { live?.hasTurnActivity == true || isAgentRunning }

  public var activityState: SessionActivityState {
    if agent != nil { return isAgentRunning ? .working : .idle }

    if let owner {
      if owner.isWaitingForInput { return .waiting }

      return owner.isBusy ? .working : .idle
    }

    guard let live, live.isRunning else { return .idle }

    if live.isWaitingForInput { return .waiting }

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

    if owner?.isWaitingForInput == true { return String(localized: .sessionWaitingElsewhere) }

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
    case .finished, .closed:
      return ""
    }
  }
}

/// The mark a session shows wherever it is listed: its status, and for a working session what it works on and how far it has come.
public enum SessionMark: Equatable {
  case waiting, failed, unread
  /// Working with nothing to count.
  case streaming
  /// Working through a task list, steps done of all its steps.
  case tasks(done: Int, total: Int)
  /// Waiting on background agents, finished of those started since the first turn that started one still running.
  case agents(done: Int, total: Int)

  /// Nil when the session is finished and read, or closed. Waiting on you comes first, then agents, then a task list.
  @MainActor
  public init?(_ session: Session) {
    switch StatusMark(session) {
    case nil: return nil
    case .waiting: self = .waiting
    case .failed: self = .failed
    case .unread: self = .unread
    case .running:
      if let agents = session.agentCounts {
        self = .agents(done: agents.done, total: agents.total)
      } else if let steps = session.stepCounts {
        self = .tasks(done: steps.done, total: steps.total)
      } else {
        self = .streaming
      }
    }
  }

  public var status: StatusMark {
    switch self {
    case .waiting: .waiting
    case .failed: .failed
    case .unread: .unread
    case .streaming, .tasks, .agents: .running
    }
  }

  /// The share of the counted work done.
  public var fraction: Double? {
    switch self {
    case .tasks(let done, let total), .agents(let done, let total): Double(done) / Double(total)
    default: nil
    }
  }
}

extension Session {
  /// The session's own background agents started from the first turn that started one still running, nil when none runs.
  fileprivate var agentCounts: (done: Int, total: Int)? {
    guard agent == nil else { return nil }

    let agents = Dictionary(transcript.tasks.filter { $0.kind == .agent && $0.parentId == nil && $0.isBackground }.map { ($0.id, $0) }) { first, _ in first }
    let launched = transcript.turns.map { $0.toolCallIds.compactMap { agents[$0] } }
    guard let first = launched.firstIndex(where: { $0.contains { $0.status.isActive } }) else { return nil }

    let started = launched[first...].joined()
    return (started.count { !$0.status.isActive }, started.count)
  }

  /// The task list's steps while some are left: the desktop app's plan, else the CLI's task list.
  fileprivate var stepCounts: (done: Int, total: Int)? {
    guard agent == nil else { return nil }

    // Reading the plan reads every prompt, so a transcript without a plan call skips it.
    let plan = transcript.toolCalls.contains { $0.name == planToolName } ? transcriptPlan(transcript).steps.map { $0.status == .completed } : []
    let steps = plan.isEmpty ? (live?.taskList.tasks ?? TaskList(transcript).tasks).map { $0.status == .completed } : plan
    let done = steps.count { $0 }
    return done < steps.count ? (done, steps.count) : nil
  }
}
