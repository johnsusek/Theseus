import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// One conversation's session and its process: starting it, starting it over in a worktree or on another model, and discarding a
/// blank one. A new conversation starts its process before its first prompt, so a blank one can still move to a worktree or a custom
/// model by starting over with nothing lost.
@MainActor @Observable
public final class Conversation {
  /// Hears how a start ended, with the generation of the start it reports on.
  public typealias Settled = @MainActor (_ result: Result<Session, any Error>, _ generation: Int) -> Void

  /// The project folder the conversation belongs to.
  public let project: URL
  /// Nil while the process starts, and after a failed start.
  public private(set) var session: Session?
  /// The newest start, or the session a conversation that already existed was given.
  @ObservationIgnored public private(set) var starting: Task<Session, any Error>?
  /// True after the newest start failed, until the next start.
  @ObservationIgnored public private(set) var startFailed = false
  /// The worktree a new conversation's process starts in, under `<repo>/.claude/worktrees/`.
  @ObservationIgnored public private(set) var worktree: String?
  /// The server and model a new conversation's process starts on; nil for Claude.
  @ObservationIgnored public private(set) var customModel: CustomModelRef?
  /// The project folder a new conversation's session is filed in when it starts.
  @ObservationIgnored public var folderId: String?
  /// True once a prompt has gone out, or the conversation took a session that already existed.
  @ObservationIgnored public private(set) var hasSent = false
  /// The last send, so prompts reach the CLI in the order they were typed.
  @ObservationIgnored public private(set) var sending: Task<Void, Never>?
  /// Prompts sent and not yet echoed back by the CLI.
  @ObservationIgnored public private(set) var sent: [SentPrompt] = []
  /// The earlier prompt the draft holds to send again. Until it is sent, the conversation shows only what came before its turn.
  @ObservationIgnored public private(set) var edit: PromptEdit?
  /// The edit a send is taking the conversation back for, which keeps the later turns out of sight until the session has let them go.
  @ObservationIgnored public private(set) var rewinding: PromptEdit?
  /// True once the window has closed the conversation.
  @ObservationIgnored public private(set) var isClosed = false
  /// The picks the process has not answered yet, which the prompt bar shows in place of the applied ones.
  @ObservationIgnored public let pickState = ConversationPickState()
  /// Counts the starts, so only the newest one's session becomes the conversation's.
  @ObservationIgnored public private(set) var generation = 0
  /// Only a project in a git repository can start a conversation in a worktree. A repository above Theseus's own folders does not count.
  @ObservationIgnored public private(set) lazy var canUseWorktree = project.standardizedFileURL != workspace.scratchDirectory && !workspace.folderless.contains(project) && WorkspaceTrust.gitRoot(of: project) != nil

  @ObservationIgnored private let workspace: Workspace
  @ObservationIgnored private let attachedPaths: AttachedPaths
  @ObservationIgnored private let configure: @MainActor (inout SessionOptions) -> Void
  @ObservationIgnored private let authorize: Workspace.LaunchAuthorization
  @ObservationIgnored private let worktreeKept: @MainActor (ClaudeWorktree.Kept) async -> Void

  /// `attachedPaths` keeps the paths each sent prompt names, `configure` adjusts every launch's options, `authorize` approves the
  /// folder a start launches in, and `worktreeKept` hears of a discarded blank session's worktree that was kept because removing it
  /// would lose work.
  public init(workspace: Workspace, project: URL, attachedPaths: AttachedPaths, configure: @escaping @MainActor (inout SessionOptions) -> Void, authorize: @escaping Workspace.LaunchAuthorization, worktreeKept: @escaping @MainActor (ClaudeWorktree.Kept) async -> Void) {
    self.workspace = workspace
    self.project = project
    self.attachedPaths = attachedPaths
    self.configure = configure
    self.authorize = authorize
    self.worktreeKept = worktreeKept
  }

  /// A conversation that has not sent a prompt.
  public var isBlank: Bool { !hasSent && session?.transcript.turns.isEmpty != false }
  /// A process that exited before its first prompt left nothing to resume, so it starts over like a failed start.
  public var needsStart: Bool { startFailed || (!hasSent && session?.live?.isRunning == false) }
  /// The folder relative addresses and paths resolve in, and a file page may read.
  public var folder: URL { session?.workingDirectory ?? project }

  /// A conversation keeps its draft under its session's id once it has sent a prompt; before that, under its project's.
  public var draftKey: DraftKey {
    guard !isBlank || !sent.isEmpty, let id = session?.id else { return .newConversation(project: project) }

    return .session(id)
  }

  /// Takes a session that already exists. Its first send resumes it, unless its process is still running.
  public func attach(_ session: Session) {
    self.session = session
    hasSent = true
    starting = Task { session }
  }

  /// Reads the session's history. A conversation started outside Theseus has no saved picks, so its next launch takes the ones its
  /// transcript recorded, and the last chosen ones for any the transcript leaves out.
  public func loadHistory() async throws {
    guard let session else { return }

    try await workspace.loadHistory(session)
    // A conversation hidden while its history was read may have let it go again.
    guard !Task.isCancelled, session.settings == SessionSettings(), session.owner == nil, session.live?.isRunning != true, session.agent == nil else { return }

    do {
      try workspace.changeSettings(of: session) { $0 = SessionSettings(transcript: session.transcript, fallback: ConversationPickState.lastChosen, models: InitializeInfo.Model.lastReported) }
    } catch {
      log.error("Could not save recorded settings: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Starts the `claude` process, discarding the one before. `settled` hears how this start ended, with the start's generation: its
  /// session once that is the conversation's, which it no longer is after a later start or the close, or the error it failed with.
  public func start(settled: @escaping Settled) {
    // Turning the worktree on or off and switching provider let the session go first, so one still held ran in the worktree this start
    // launches in.
    if let session { discard(session, worktree: nil) }

    session = nil
    generation += 1
    let starting = Task { [workspace, project, worktree, folderId, customModel, configure, authorize] in
      try await workspace.start(in: project, folderId: folderId, settings: ConversationPickState.lastChosen, customModel: customModel, configure: { options in
        configure(&options)
        options.worktree = worktree.map { .named($0) }
      }, authorize: authorize)
    }
    self.starting = starting
    startFailed = false

    Task { [generation, worktree] in
      do {
        let session = try await starting.value
        // The start that replaced this one launches in the same worktree unless the worktree moved since.
        guard self.generation == generation else { return discard(session, worktree: worktree == self.worktree ? nil : worktree) }
        guard !isClosed else { return }

        self.session = session
        settled(.success(session), generation)
      } catch {
        if self.generation == generation { startFailed = true }

        settled(.failure(error), generation)
      }
    }
  }

  /// Turns the worktree on or off for the next start. The CLI makes the worktree as its process starts, so the blank session's process
  /// is discarded first. Only a blank conversation with nothing on its way and a started process moves; false when it did not.
  public func toggleWorktree() -> Bool {
    guard isBlank, sent.isEmpty, let session else { return false }

    discard(session, worktree: worktree)
    self.session = nil
    worktree = worktree == nil ? Self.worktreeName() : nil
    return true
  }

  /// Moves the next start to `ref`, or to Claude when nil. Discarding the old process removes its worktree, so the new one gets a
  /// worktree of its own. False when the conversation can no longer move.
  public func switchProvider(to ref: CustomModelRef?) -> Bool {
    guard canSwitchProvider else { return false }

    if let session {
      discard(session, worktree: worktree)
      self.session = nil
    }

    customModel = ref

    if worktree != nil { worktree = Self.worktreeName() }

    return true
  }

  /// The window is closing. A conversation that has sent a prompt keeps its process; one that never did is discarded once the send in
  /// flight has settled. The task returned ends once that is decided.
  @discardableResult public func close() -> Task<Void, Never> {
    isClosed = true

    return Task {
      await sending?.value
      guard !hasSent, let starting else { return }

      // A failed start has already put up its own alert.
      do {
        let session = try await starting.value
        discard(session, worktree: worktree)
      } catch {}
    }
  }

  // MARK: Sends

  /// Adds a prompt to `sent`. An edit the draft held goes with it, and the conversation stays cut at its turn until the rewind has let
  /// the later turns go.
  public func queue(_ text: String, attachments: [PromptAttachment]) -> (prompt: SentPrompt, edited: PromptEdit?) {
    let prompt = SentPrompt(uuid: UUID().uuidString.lowercased(), text: text, attachments: attachments)
    let edited = edit
    edit = nil
    rewinding = edited ?? rewinding
    sent.append(prompt)
    return (prompt, edited)
  }

  /// Sends a queued prompt once the sends before it are out and `starting` has its session, which it resumes, or takes back to before
  /// the edited turn. A shortcode applies before the text goes out. A prompt that does not go out leaves `sent` and goes back to the
  /// view through `steps.returned`.
  public func deliver(_ prompt: SentPrompt, editing edited: PromptEdit?, applying code: Shortcode?, after starting: Task<Session, any Error>?, steps: SendSteps) {
    sending = Task { [previous = sending] in
      await previous?.value

      do {
        guard let starting else { return giveBack(prompt, editing: edited, steps: steps) }

        let session: Session

        // A failed start has already put up its own alert.
        do {
          session = try await starting.value
        } catch {
          return giveBack(prompt, editing: edited, steps: steps)
        }

        let live: LiveSession

        if let edited {
          // Read before the rewind drops the later turns: an app's folder goes back to before the first of them that changed it.
          let prompts = [edited.promptId] + session.transcript.turns.filter { $0.id > edited.turn }.compactMap(\.promptId)

          live = try await workspace.rewind(session, to: edited.resumeAt, replacing: edited.promptId, configure: configure, authorize: steps.authorize)
          rewinding = nil
          try await steps.rewound(prompts)
        } else {
          live = try await workspace.open(session, configure: configure, authorize: steps.authorize)
        }

        if let code {
          do {
            try await live.apply(code)
            ConversationPickState.remember { $0.model = code.model; $0.effort = code.effort }
          } catch {
            return giveBack(prompt, prefix: code.code + ": ", failure: .shortcode(error), steps: steps)
          }
        }

        // Recorded ahead of the send, so the echo finds its files.
        attachedPaths.record(PromptAttachment.paths(of: prompt.attachments, base: folder), for: prompt.uuid, in: session.id)
        try await live.send(PromptAttachment.blocks(text: prompt.text, attachments: prompt.attachments, base: folder), uuid: prompt.uuid)
        hasSent = true
      } catch {
        // A conversation that was not taken back still has the turn to edit.
        giveBack(prompt, editing: rewinding == nil ? nil : edited, failure: .send(error), steps: steps)
      }
    }
  }

  /// Takes the prompts queued behind the running turn back, once each is out of the CLI's queue, and hands each to `returned`. One the
  /// turn has already taken in stays where it is.
  public func editQueued(returned: @escaping @MainActor (SentPrompt) -> Void, failed: @escaping @MainActor (any Error) -> Void) {
    guard let live = session?.live else { return }

    let queued = sent
    Task { [sending] in
      await sending?.value

      do {
        for prompt in queued where try await live.cancelQueued(prompt.uuid) {
          unqueue(prompt, editing: nil)
          returned(prompt)
        }
      } catch {
        failed(error)
      }
    }
  }

  /// Drops the prompts the CLI has echoed, and an edit whose turn another version of its prompt, or of one before it, took away.
  public func syncWithTranscript() {
    guard let session else { return }

    if !sent.isEmpty {
      let echoed = Set(session.transcript.messages.compactMap(\.uuid))
      sent.removeAll { echoed.contains($0.uuid) }
    }

    if let edit, session.transcript.turns.first(where: { $0.id == edit.turn })?.promptId != edit.promptId { self.edit = nil }
  }

  // MARK: Edits

  /// Takes the prompt of `turn` back to send again from the message `messageId`, keeping `draft` and `attachments` for Cancel Edit.
  /// Edit on another prompt keeps the draft the first edit replaced. False when the turn has no prompt.
  public func beginEdit(of turn: Int, resumingAt messageId: String, draft: String, attachments: [PromptAttachment]) -> Bool {
    guard let promptId = session?.transcript.turns.first(where: { $0.id == turn })?.promptId else { return false }

    edit = PromptEdit(turn: turn, promptId: promptId, resumeAt: messageId, draft: edit?.draft ?? draft, attachments: edit?.attachments ?? attachments)
    return true
  }

  /// Ends the edit, returning it for its draft to go back in the field.
  public func cancelEdit() -> PromptEdit? {
    defer { edit = nil }

    return edit
  }

  // MARK: Picks

  /// No process runs this conversation, so its picks are the settings its next launch passes.
  public var awaitsLaunch: Bool { session?.live?.isRunning != true }
  /// The Claude models to pick from: the running process's, else the list the last one reported. A custom-model process reports
  /// its aliases resolved to the server's model, so its conversation lists the last Claude ones.
  public var models: [InitializeInfo.Model] {
    guard session?.customModel == nil else { return InitializeInfo.Model.lastReported }

    return session?.live?.initializeInfo?.models ?? InitializeInfo.Model.lastReported
  }
  /// The picks in effect: the ones changed in the prompt bar over the session's own settings.
  public var appliedPicks: ConversationPickState.Values { pickState.applied(to: session, among: models) }

  /// A running process takes picks once it has answered `initialize`. A stopped one takes them until a prompt is on its way, since its launch reads them then.
  public var canPick: Bool {
    guard let session, session.owner == nil, session.agent == nil else { return false }

    return awaitsLaunch ? sent.isEmpty : session.live?.initializeInfo != nil
  }

  /// A conversation can move between Claude and a custom model until its first prompt, since its process starts over with nothing lost.
  /// One whose start failed has no session, and can move too.
  public var canSwitchProvider: Bool { (canPick || startFailed) && isBlank && sent.isEmpty }
  /// The custom model the session runs on, or the one a failed start was for.
  public var pickedCustomModel: CustomModelRef? { session?.customModel ?? customModel }

  /// The CLI's switch to another model while it holds, the pick that undoes it (the session's own when it names the model switched
  /// from) and the title of the item that makes that pick.
  public var modelFallback: (fallback: ModelFallback, value: String, title: String)? {
    guard let session, session.customModel == nil, let fallback = session.modelFallback else { return nil }

    let models = models
    let model = models.model(applied: fallback.original, preferredValue: session.settings.model)
    return (fallback, model?.value ?? fallback.original, switchBackTitle(modelName(model, id: fallback.original, among: models)))
  }

  /// Puts a prompt that was not sent back for the view, forgetting the paths it was to go out with.
  private func giveBack(_ prompt: SentPrompt, prefix: String = "", editing: PromptEdit? = nil, failure: SendFailure? = nil, steps: SendSteps) {
    unqueue(prompt, editing: editing)
    steps.returned(prompt, prefix, failure)
  }

  /// `editing` is the edit the prompt was to be sent for, when the conversation was not taken back for it, so the draft still edits it.
  private func unqueue(_ prompt: SentPrompt, editing: PromptEdit?) {
    if let editing {
      rewinding = nil
      edit = editing
    }

    sent.removeAll { $0 == prompt }
    attachedPaths.remove(prompt.uuid)
  }

  /// Also removes `worktree`, the one the blank session started in, with its branch, unless removing it would lose work.
  private func discard(_ session: Session, worktree: String?) {
    Task { [workspace, worktree, project, worktreeKept] in
      do {
        try await workspace.close(session)
        guard let worktree, let made = try await ClaudeWorktree.list(in: project).first(where: { $0.name == worktree }) else { return }

        try await made.removeIfUntouched(from: project)
      } catch let kept as ClaudeWorktree.Kept {
        await worktreeKept(kept)
      } catch {
        log.error("Could not discard a blank session: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  private static func worktreeName() -> String { "theseus-" + UUID().uuidString.prefix(8).lowercased() }
}
