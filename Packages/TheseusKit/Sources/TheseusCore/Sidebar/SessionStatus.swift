import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Whether a session waits on the user, runs a turn or does neither.
public enum SessionActivityState {
  case waiting, working, idle

  /// The one busy rule: a turn is under way until it ends, waiting on you included.
  public var isBusy: Bool { self != .idle }
}

/// A session's status in one value, read from its process here, the app that has it open or its subagent task. Every status a
/// list shows is made from it: `RowStatus`, `StatusMark`, `SessionMark`, the sidebar's status and `AttentionCounts`.
public struct SessionState: Equatable {
  /// Whether it waits, works or is idle.
  public let activity: SessionActivityState
  /// The last turn failed, the process here died, or a subagent's task failed.
  public let isFailed: Bool
  /// A process, here or in another app, has the session open.
  public let isOpen: Bool
  /// A turn ended after the session was last shown.
  public let isUnread: Bool
  public let isArchived: Bool

  /// Waiting on you or holding a reply not yet read, whatever else it does, unless archived.
  public var needsAttention: Bool { !isArchived && (activity == .waiting || isUnread) }
}

/// A session's state, what needs you first and what is closed last.
public enum RowStatus {
  case waiting, failed, running, finished, closed

  /// Made from `state`. Closed without a process; finished once a process, here or in another app, is up and idle; failed when the last turn failed or the process died.
  public init(_ state: SessionState) {
    if state.activity == .waiting {
      self = .waiting
    } else if state.isFailed {
      self = .failed
    } else if state.activity == .working {
      self = .running
    } else {
      self = state.isOpen ? .finished : .closed
    }
  }
}

extension Session {
  /// Busy as its own conversation shows it. Another app reports busy while background agents run after the turn it shows has
  /// ended, so a session open there is busy only while that turn runs.
  public var isBusyInConversation: Bool { activityState.isBusy && (owner == nil || transcript.turns.last?.status == .running) }

  /// The Mac stays awake while a process here has a turn under way and while a subagent runs, wherever its root session runs. A
  /// session another app has open never keeps it awake.
  public var shouldStayAwake: Bool { activityState.isBusy && owner == nil }

  /// Whether the session waits, works or is idle, read from its subagent task, the app that has it open or its process here.
  public var activityState: SessionActivityState {
    if agent != nil { return isAgentRunning ? .working : .idle }

    if let owner {
      if owner.status == "waiting" { return .waiting }

      return owner.isBusy ? .working : .idle
    }

    guard let live, live.isRunning else { return .idle }

    if !live.pendingPermissions.isEmpty || live.state == .requiresAction { return .waiting }

    return live.state == .running ? .working : .idle
  }

  /// The session's status in one value. Read once per use; a subagent is never open or waiting, and a session another app has open never fails here.
  public var state: SessionState {
    let (failed, open): (Bool, Bool) = if agent != nil {
      (agentTask?.status == .failed, false)
    } else if owner != nil {
      (false, true)
    } else if let live {
      (live.exit.map { $0.failure != nil || ($0.code ?? 0) != 0 } == true || lastTurnStatus == .failed, live.isRunning)
    } else {
      (lastTurnStatus == .failed, false)
    }

    return SessionState(activity: activityState, isFailed: failed, isOpen: open, isUnread: isUnread, isArchived: isArchived)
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

    switch RowStatus(state) {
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
  /// Waiting on the user.
  case waiting
  /// The last turn or the process failed.
  case failed
  /// Holding a reply not yet read.
  case unread
  /// Idle until a wakeup it scheduled, which also stands in for the unread mark.
  case scheduled(at: Date, isUnread: Bool)
  /// Working with nothing to count.
  case streaming
  /// Working through a task list, steps done of all its steps.
  case tasks(done: Int, total: Int)
  /// Waiting on background agents, finished of those started since the first turn that started one still running.
  case agents(done: Int, total: Int)

  /// Nil when the session is finished and read with no wakeup ahead, or closed. Waiting on you comes first, then agents, then a task
  /// list. Made from the session's `state`, with the counts of a working one.
  @MainActor
  public init?(_ session: Session, now: Date = .now) {
    let state = session.state

    if RowStatus(state) == .finished, session.agent == nil, let wakeup = session.tail.wakeup, wakeup > now {
      self = .scheduled(at: wakeup, isUnread: state.isUnread)
      return
    }

    switch StatusMark(state) {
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

  /// The status mark it shows, with every working case as running. A scheduled wakeup shows unread while its reply is.
  public var status: StatusMark? {
    switch self {
    case .waiting: .waiting
    case .failed: .failed
    case .unread: .unread
    case .scheduled(_, let isUnread): isUnread ? .unread : nil
    case .streaming, .tasks, .agents: .running
    }
  }

  /// The share of the counted work done, from 0 to 1. Nil when nothing is counted.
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

  /// The task list's steps while some are left: the desktop app's plan, else the CLI's task list. Nil for a single step, which has no progress to show.
  fileprivate var stepCounts: (done: Int, total: Int)? {
    guard agent == nil else { return nil }

    // Reading the plan reads every prompt, so a transcript without a plan call skips it.
    let plan = transcript.toolCalls.contains { $0.kind == .planUpdate } ? transcriptPlan(transcript).steps.map { $0.status == .completed } : []
    let steps = plan.isEmpty ? (live?.taskList.tasks ?? TaskList(transcript).tasks).map { $0.status == .completed } : plan
    let done = steps.count { $0 }
    return steps.count > 1 && done < steps.count ? (done, steps.count) : nil
  }
}
