import ClaudeEngine
import Foundation

/// Another process that has a session open, such as `claude` in a terminal or the Claude app, from the CLI's `sessions/<pid>.json`.
public struct SessionOwner: Sendable, Equatable {
  /// The process id the file is named for.
  public var pid: Int32
  /// `idle`, `busy`, or `waiting` while it asks its user something.
  public var status: String
  /// How the process was started: `cli`, `claude-desktop` and others.
  public var entrypoint: String?

  /// Whether the process is doing anything but waiting for a prompt.
  public var isBusy: Bool { status != "idle" }
}

/// The subagent a session is: the Agent call that started it, from the agent's `agent-<id>.meta.json`.
public struct SessionAgent: Sendable, Equatable {
  /// The id of the Agent call that started the agent.
  public let toolUseId: String
  /// The agent's type, such as `Explore`.
  public let type: String?
  /// The CLI marks an agent finished once it has reported back, or waits on its own background work.
  public let isFinished: Bool
}

/// When a session's history was read: the transcript's date and size, and whether the last turn was left open.
struct HistoryStamp: Equatable, Sendable {
  var modified: Date?
  var size: Int?
  var leavesTurnOpen: Bool
  var isOwned: Bool
}

/// One Claude conversation, on disk as `<id>.jsonl`, whether or not a process is attached to it. A subagent is a session too, under
/// the session that started it, on disk as `<session id>/subagents/agent-<id>.jsonl`; its transcript comes from its parent's.
@MainActor @Observable
public final class Session: Identifiable {
  /// The CLI's session id, or `agent-<id>` for a subagent.
  public let id: String
  /// The project the session is filed under.
  @ObservationIgnored public internal(set) weak var project: Project?
  /// `<id>.jsonl`, once the CLI has written it.
  public internal(set) var transcriptFile: URL?
  /// History from `Workspace.loadHistory`, then whatever the live process adds.
  public internal(set) var transcript = Transcript() {
    didSet {
      transcriptRevision &+= 1
      noteLastTurn()

      for child in children where child.agent != nil && child.historyLoad != nil { refreshAgentHistory(child) }
    }
  }
  /// Goes up by one with every change to `transcript`, so a view can tell an unchanged transcript without comparing it.
  @ObservationIgnored public private(set) var transcriptRevision = 0

  /// The directory the CLI ran in: the project, or one of its worktrees.
  public private(set) var workingDirectory: URL {
    didSet { worktree = ClaudePaths.worktree(of: workingDirectory)?.name }
  }
  /// The worktree name when the session ran in `<project>/.claude/worktrees/<name>`.
  public private(set) var worktree: String?
  /// The git branch the transcript's first line records.
  public private(set) var gitBranch: String?
  /// The date on the transcript's first line, or when the session started here.
  public internal(set) var createdAt: Date?
  /// When the transcript file last changed. A process run here moves it forward at most every 30 seconds while frames arrive.
  public internal(set) var updatedAt: Date
  /// The title the CLI saved, from `/rename` or its own naming.
  public internal(set) var customTitle: String?
  /// The last prompt the user typed.
  public internal(set) var lastPrompt: String?
  /// The last turn's `wrap_up` recap, else its last reply. Nil before any reply.
  public internal(set) var closing: String?
  /// The last turn's `wrap_up` question when it has reply buttons.
  public internal(set) var ask: NextStep?
  /// What the last turn left behind: an early stop, how full the context was and a scheduled wakeup.
  public internal(set) var tail = TurnTail()

  /// Closing the next-step card drops its question from the sidebar row too.
  public func dismissAsk() { ask = nil }
  /// The title set through `Workspace.rename`, which wins over the CLI's.
  public internal(set) var appTitle: String?
  private var archivedItself = false
  /// Archived itself or under an archived session, so a subsession archives with its parent.
  public internal(set) var isArchived: Bool {
    get { archivedItself || parent?.isArchived == true }
    set { archivedItself = newValue }
  }
  /// Kept at the top of a session list.
  public internal(set) var isPinned = false
  /// The id of the project folder this session is filed in.
  public internal(set) var folderId: String?
  /// The session this one forked from, whose transcript holds this one's history until this one's first prompt writes its own.
  @ObservationIgnored weak var forkedFrom: Session?
  /// Made by Fork from Here, which its sidebar row marks.
  public internal(set) var isFork = false
  /// The uuid of a prompt on the branch the conversation shows, from `Workspace.showBranch`. Nil for the transcript's newest branch.
  public internal(set) var branch: String?
  /// The raw value of the transcript level picked for this conversation alone, from `Workspace.setTranscriptLevel`. Nil follows its
  /// project's level.
  public internal(set) var transcriptLevel: Int?
  /// The name of the lens the conversation's transcript shows, from `Workspace.setTranscriptLens`. Nil shows the whole transcript.
  public internal(set) var transcriptLens: String?
  /// The model, effort, permission mode and fast mode the next launch passes: the picks, and the mode the CLI itself moved to. Set from
  /// the session's record once the record is saved; `LiveSession.applied` holds what a running process has in force.
  public internal(set) var settings = SessionSettings()
  /// The server and model this conversation runs on; nil for Claude.
  public internal(set) var customModel: CustomModelRef?
  /// The session that started this one as a subsession.
  @ObservationIgnored public internal(set) weak var parent: Session?
  /// In no particular order.
  public internal(set) var children: [Session] = []
  /// Set for a subagent, whose parent is the session or agent that started it.
  public internal(set) var agent: SessionAgent?
  /// The attached process, from `Workspace.start` or `Workspace.open`. It stays after the process exits so its exit status and task list stay readable.
  public internal(set) var live: LiveSession?
  /// The other process that has this session open. Nil while it runs here or nowhere.
  public internal(set) var owner: SessionOwner?
  /// When this app last showed the session, from `Workspace.markRead`.
  public internal(set) var readAt: Date?
  /// The user stopped a turn here and has sent nothing since, so nothing but the user starts the next one.
  public internal(set) var isStoppedByUser = false
  /// When a turn last ended in a process this app ran.
  public internal(set) var turnEndedAt: Date?
  /// The desktop app's view of the session, from `Workspace.readDesktop`. Nil for a session it does not have.
  public private(set) var desktop: DesktopMarks?
  /// The read of the transcript from disk, in flight or done. A session started here has nothing to read.
  @ObservationIgnored var historyLoad: Task<Void, any Error>?
  @ObservationIgnored var opening: Task<LiveSession, any Error>?
  @ObservationIgnored var historyReader: TranscriptHistoryReader?
  @ObservationIgnored var historyGeneration = 0
  @ObservationIgnored var agentHistoryRevisions: [UUID] = []
  @ObservationIgnored var releasesHistory = false
  /// The transcript as it was when its summary was last read, for a session another process has open whose history is not read here.
  @ObservationIgnored var summaryStamp: HistoryStamp?
  var unloadedHistory: (firstPrompt: String?, lastStatus: Turn.Status?, lastStartedAt: Date?)? {
    didSet { noteLastTurn() }
  }
  /// The last turn's status and start, kept apart from `transcript` so lists that sort or mark by them do not run again on every
  /// streamed frame.
  public private(set) var lastTurnStatus: Turn.Status?
  /// When the last turn started.
  public private(set) var lastTurnStartedAt: Date?
  /// How many background tasks of each kind are active, kept apart from `transcript` for the same reason.
  public private(set) var backgroundWork: [ClaudeTask.Kind: Int] = [:]
  /// The background Bash commands that are running, kept apart from `transcript` for the same reason.
  public private(set) var backgroundShells: [BackgroundShell] = []

  /// The text of the first prompt, from the summary read on `reload` until the history loads.
  public var firstPrompt: String? { unloadedHistory?.firstPrompt ?? transcript.turns.lazy.compactMap { $0.prompt?.text }.first }

  /// The app's title, else the CLI's custom title, else the last prompt.
  public var title: String? { appTitle ?? customTitle ?? lastPrompt }

  func refreshAgentHistory(_ child: Session) {
    let frames = child.agent.flatMap { transcript.agentFrames($0.toolUseId) }
    let revisions = frames.map { [$0.root.revision] + $0.nested.map(\.revision) } ?? []
    // The projection can use task updates from the main transcript even when a task has no parent recorded there.
    let updates = { (projected: Transcript) in projected.tasks.compactMap { self.transcript.task($0.id)?.revision } }
    guard child.agentHistoryRevisions != revisions + updates(child.transcript) else { return }

    let projected = frames.map(transcript.agentTranscript) ?? Transcript()
    child.agentHistoryRevisions = revisions + updates(projected)
    child.transcript = projected
  }

  /// The session whose process runs a subagent, at the top of its agents; the session itself for one that is not a subagent.
  public var agentRoot: Session? {
    var root: Session? = self

    while let session = root, session.agent != nil { root = session.parent }

    return root
  }

  /// A subagent's task in its root session's transcript, which holds every agent's, while that transcript is read.
  public var agentTask: ClaudeTask? { agent.flatMap { agentRoot?.transcript.task($0.toolUseId) } }

  /// A subagent is running while a process has its root session open and its task is active, or, with the root's transcript unread,
  /// until the CLI marks it finished.
  public var isAgentRunning: Bool {
    guard let agent, agentRoot?.live?.isRunning == true || agentRoot?.owner != nil else { return false }

    return agentTask.map(\.status.isActive) ?? !agent.isFinished
  }

  /// A turn ended, here or in the desktop app, after the session was last shown in either. Subagents are never unread.
  public var isUnread: Bool {
    guard agent == nil, let ended = [turnEndedAt, desktop?.turnEndedAt].compactMap(\.self).max() else { return false }

    guard let seen = [readAt, desktop?.seenUntil].compactMap(\.self).max() else { return true }

    return ended > seen
  }

  init(id: String, workingDirectory: URL, updatedAt: Date, createdAt: Date? = nil, settings: SessionSettings = SessionSettings(), customModel: CustomModelRef? = nil) {
    self.id = id
    self.workingDirectory = workingDirectory
    self.worktree = ClaudePaths.worktree(of: workingDirectory)?.name
    self.updatedAt = updatedAt
    self.createdAt = createdAt
    self.settings = settings
    self.customModel = customModel
  }

  /// Takes what the session's transcript says about it, and the desktop app's view of it.
  func apply(_ summary: TranscriptSummary, desktop: DesktopMarks?) {
    transcriptFile = summary.file
    workingDirectory = summary.workingDirectory
    gitBranch = summary.gitBranch
    createdAt = summary.createdAt
    updatedAt = summary.updatedAt
    customTitle = summary.customTitle
    lastPrompt = summary.lastPrompt
    closing = summary.closing
    ask = summary.ask
    tail = summary.tail
    self.desktop = desktop
  }

  func setDesktop(_ marks: DesktopMarks?) { desktop = marks }

  private func noteLastTurn() {
    let last = transcript.turns.last
    let status = last?.status ?? unloadedHistory?.lastStatus
    let started = last?.startedAt ?? unloadedHistory?.lastStartedAt

    if lastTurnStatus != status { lastTurnStatus = status }

    if lastTurnStartedAt != started { lastTurnStartedAt = started }

    let work = transcript.tasks.reduce(into: [ClaudeTask.Kind: Int]()) { counts, task in
      if task.isBackground, task.status.isActive, let kind = task.kind { counts[kind, default: 0] += 1 }
    }

    if backgroundWork != work { backgroundWork = work }

    let shells = transcript.tasks.compactMap { BackgroundShell($0, in: transcript) }

    if backgroundShells != shells { backgroundShells = shells }
  }
}

/// A background Bash command while it runs. Its output comes from the CLI by `taskId`.
public struct BackgroundShell: Equatable, Sendable {
  /// The CLI's task id, which `stopTask` and `taskOutput` take.
  public let taskId: String
  /// The id of the Bash call that started the command.
  public let toolUseId: String
  /// The Bash call's description.
  public let description: String
  /// The command line from the Bash call's input.
  public let command: String?

  init?(_ task: ClaudeTask, in transcript: Transcript) {
    guard task.isRunningShell, let taskId = task.taskId, let toolUseId = task.toolUseId else { return nil }

    self.taskId = taskId
    self.toolUseId = toolUseId
    description = task.description
    command = transcript.toolCall(toolUseId)?.input["command"]?.string
  }
}
