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
