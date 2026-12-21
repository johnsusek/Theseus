import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Observation
import TheseusCore
import TheseusUI

/// One conversation, shown in its project's window beside the sidebar while it is the window's current one.
final class ConversationController: NSObject, NSMenuItemValidation, RowRequestActions {
  let project: URL
  unowned let app: AppDelegate
  /// The window the conversation belongs to, which can change when it moves to a new window.
  unowned var host: ProjectWindowController
  let content = ConversationView()
  var session: Session? { display.session }
  private var starting: Task<Session, any Error>?
  private(set) var startFailed = false
  /// The worktree a new conversation's process starts in, under `<repo>/.claude/worktrees/`.
  private var worktree: String?
  /// The server and model a new conversation's process starts on; nil for Claude.
  var customModel: CustomModelRef?
  /// Whether the custom model's server needs Local Network access, read once for each process, which reads the server list as it launches.
  private var localNetwork: (session: String, process: ObjectIdentifier?, isLocal: Bool)?
  /// The project folder a new conversation's session is filed in when it starts.
  var folderId: String?
  /// Only a project in a git repository can start a conversation in a worktree.
  private lazy var canUseWorktree = project.standardizedFileURL != app.workspace.scratchDirectory && WorkspaceTrust.gitRoot(of: project) != nil
  /// The last send, so prompts reach the CLI in the order they were typed.
  var sending: Task<Void, Never>?
  var hasSent = false
  /// Prompts sent and not yet echoed back by the CLI.
  var sent: [SentPrompt] = []
  /// The earlier prompt the draft holds to send again. Until it is sent, the conversation shows only what came before its turn.
  var edit: PromptEdit?
  /// The edit a send is taking the conversation back for, which keeps the later turns out of sight until the session has let them go.
  var rewinding: PromptEdit?
  private var isClosed = false
  /// Counts the sessions this conversation has started, so only the newest one's observation keeps running.
  private var generation = 0
  /// When the session last went from idle to busy, which the activity timer counts from until the turn has a date.
  private var busySince: Date?
  /// How many of the session's issues are already in the log.
  private var loggedIssues = 0
  private let contextPopover = ControlPopover()
  private(set) lazy var viewer = Viewer(conversation: self, store: app.viewerStore)
  let pickState = ConversationPickState()
  /// The Viewer waits for an existing conversation's history, whose calls place the pages the user opened.
  private var historyLoading: Task<Void, Never>?
  /// The turn a search result asked for, shown once the history is on screen.
  private var foundTurn: (turn: Int, query: String?)?
  /// The rows opened in the Activity panel and the reader's place there, kept while the panel lists another conversation or is closed.
  var activityPlace: TranscriptView.Place?
  /// The right panel shows the Activity list in place of the Viewer while this conversation is on screen. A new conversation starts
  /// as the last one set it.
  lazy var panelShowsActivity = host.isProject && UserDefaults.standard.bool(forKey: ProjectWindowController.showsActivityKey)
  private var historyRelease: Task<Void, Never>?
  private var streamingRefresh: Task<Void, Never>?
  private var renderedTranscriptRevision: Int?
  @Observable fileprivate final class Display {
    var session: Session?
    var isShown = false
    var isLoadingHistory = false
    var showsHistory = false
  }

  private let display = Display()
  /// Counts the times the history started watching the workspace, so only the newest pass runs.
  private var historyWatch = 0
  /// The same for the history's cells, restarted after each `show`.
  private var historyCellsWatch = 0
  /// The session id a relaunch reopens the window with: a conversation is worth restoring by its id once it has a turn.
  private(set) var restorableSessionId: String? {
    didSet { if restorableSessionId != oldValue { app.saveWindows() } }
  }

  var window: NSWindow? { isClosed ? nil : host.window }
  var isShown: Bool { !isClosed && host.current === self }
  /// A conversation that has not sent a prompt, which New Conversation returns to.
  var isBlank: Bool { !hasSent && session?.transcript.turns.isEmpty != false }
  /// A subagent's conversation has no prompt.
  var focusView: NSView { session?.agent == nil ? content.prompt.textView : content.transcript.textView }
  private var isBusy: Bool { session?.isBusyInConversation == true }

  /// What the breadcrumbs name: History while its page covers the conversation.
  var conversationTitle: String {
    if showsHistory { return String(localized: .historyTitle) }

    return session?.rowTitle ?? String(localized: .conversationNew)
  }

  var showsHistory: Bool {
    get { display.showsHistory }
    set {
      display.showsHistory = newValue
      content.showsHistory = newValue
    }
  }

  /// A new conversation's placeholder; in the panel of an app with no Swift files yet, the question that starts it.
  private var newPlaceholder: String {
    if case .appPanel = host.style, ExtensionSources.files(in: project).isEmpty { return String(localized: .appPanelPlaceholder) }

    return String(localized: .conversationPlaceholderNew)
  }

  /// A blank conversation when `session` is nil, which starts its process at once; otherwise that session's conversation.
  init(app: AppDelegate, host: ProjectWindowController, session existing: Session?) {
    self.app = app
    self.host = host
    project = host.project
    super.init()

    content.prompt.placeholder = newPlaceholder
    content.prompt.onSend = { [unowned self] in send() }
    content.prompt.onStop = { [unowned self] in stopSession(nil) }
    content.prompt.onDraftChange = { [unowned self] text in
      Drafts.set(text, for: draftId)

      showPicks(takeShortcode()?.shortcode)
    }
    content.prompt.onAttachmentsChange = { [unowned self] attachments in Drafts.setAttachments(attachments, for: draftId) }
    content.transcript.onDecision = { [unowned self] request, decision in session?.live?.respond(to: request, with: decision) }
    wire(content.transcript)
    content.transcript.onReply = { [unowned self] text in send(text) }
    content.transcript.onOpenAgent = { [unowned self] toolUseId in openAgent(toolUseId) }
    content.transcript.onFork = { [unowned self] messageId in fork(at: messageId) }
    content.transcript.onEdit = { [unowned self] turn, messageId, prompt in beginEdit(of: turn, resumingAt: messageId, prompt: prompt) }
    content.transcript.onShowVersion = { [unowned self] promptId in showVersion(promptId) }
    content.prompt.onCancel = { [unowned self] in
      guard edit != nil else { return false }

      cancelEdit(nil)
      return true
    }
    content.transcript.onCloseNextStep = { [unowned self] in session?.dismissAsk() }
    // Stopping the turn keeps the queued prompts, which the CLI then runs.
    content.transcript.onSendNow = { [unowned self] in stopSession(nil) }
    content.transcript.onEditQueued = { [unowned self] in editQueued() }
    content.prompt.bar.worktree.target = self
    content.prompt.bar.worktree.action = #selector(toggleWorktree(_:))
    content.prompt.bar.meter.target = self
    content.prompt.bar.meter.action = #selector(showContext(_:))
    content.prompt.bar.usage.action = #selector(ProjectWindowController.showPlanUsage(_:))
    keepCurrent(self) { controller in
      guard !controller.isClosed else { return }

      controller.content.prompt.bar.plan = controller.host.planMeter
    }

    wirePicks()
    keepCurrent(self) { controller in
      let picked = controller.session.flatMap { TranscriptLevels.shared.level(of: $0.id) }
      let level = picked ?? ProjectViewSettings.of(controller.project).transcriptLevel
      controller.content.prompt.bar.picksTranscript = picked != nil

      if controller.content.transcript.level != level { controller.content.transcript.level = level }
    }

    content.historyPage.history.onOpen = { [unowned self] picked in
      showsHistory = false
      app.showConversation(picked)
    }
    content.historyPage.history.outline.onEscape = { [unowned self] in toggleHistory(nil) }

    if let existing {
      attach(existing)
    } else {
      start()
    }

    content.prompt.draft = Drafts.text(for: draftId)
    content.prompt.attachments = Drafts.attachments(for: draftId)
  }

  /// Links, file rows and page cards in this conversation's transcript, or in the Activity panel while it lists this conversation,
  /// open here.
  func wire(_ transcript: TranscriptView) {
    transcript.onLink = { [unowned self] link in openLink(link) }
    transcript.onOpenPage = { [unowned self] address in showInViewer(.page(address)) }
    transcript.onOpenFile = { [unowned self] path in showInViewer(.file(FilePaths.resolve(path, in: folder))) }
    transcript.fileOfLink = { [unowned self] link in Self.file(ofLink: link, in: folder) }
    transcript.fileActions.window = { [unowned self] in window }
    connectSidebar(to: transcript.fileActions)
  }

  /// The file a transcript link names, in `folder` or a subfolder of it; nil for a link that is no file.
  static func file(ofLink link: Any, in folder: URL) -> URL? {
    if let url = link as? URL, [sessionLinkScheme, toggleScheme, turnLinkScheme].contains(url.scheme) { return nil }

    guard let target = FilePaths.target(ofLink: link, in: folder) else { return nil }

    return FileManager.default.fileExists(atPath: target.path) ? target : FilePaths.inSubfolder(target, of: folder) ?? target
  }

  func connectSidebar(to actions: FileActions) {
    actions.revealInSidebar = { [unowned self] url in host.revealInSidebar(url) }
    actions.sidebarHolds = { [unowned self] url in host.files?.holds(url) == true }
    actions.pinProject = host.project
    actions.pinTarget = host
  }

  /// A conversation keeps its draft under its session's id once it has sent a prompt; before that, under its project's.
  private var draftId: String {
    guard !isBlank || !sent.isEmpty, let id = session?.id else { return "new " + project.path }

    return id
  }

  // MARK: Session

  /// Starts the `claude` process. A failed start is reported once, and the next send tries again.
  func start() {
    if let session { discard(session) }

    display.session = nil

    loggedIssues = 0
    generation += 1
    let starting = Task { [workspace = app.workspace, project, worktree, folderId, customModel] in
      try await workspace.start(in: project, folderId: folderId, settings: .lastChosen, customModel: customModel, configure: { options in
        GeneralSettings.configureLaunch(&options)
        options.worktree = worktree.map { .named($0) }
      }, authorize: confirmProjectTrust)
    }
    self.starting = starting
    startFailed = false

    Task { [generation] in
      do {
        let session = try await starting.value
        guard !isClosed, self.generation == generation else { return }

        display.session = session

        // New Conversation from a folder can pick the folder after the launch captured it.
        if session.folderId != folderId {
          do {
            try app.workspace.setFolder(folderId, for: [session])
          } catch {
            showError(error, as: String(localized: .sidebarFolderFailed), on: window)
          }
        }

        if display.isShown { app.workspace.retainHistory(session) } else { releaseHistory(session) }

        observeSession()
      } catch {
        startFailed = true
        guard !(error is ProjectTrust.Declined) else { return }

        report(error, as: String(localized: .conversationStartFailed))
        guard !isClosed, self.generation == generation else { return }

        showPicks(draftShortcode()?.shortcode)
      }
    }
  }

  /// The CLI makes the worktree as its process starts, so turning it on or off starts the blank conversation over.
  @objc private func toggleWorktree(_ sender: Any?) {
    guard isBlank, sent.isEmpty, let session else { return }

    discard(session)
    display.session = nil
    worktree = worktree == nil ? Self.worktreeName() : nil
    content.prompt.bar.usesWorktree = worktree != nil
    start()
  }

  /// Starts the blank conversation's process over on `ref`, or on Claude when nil. Discarding the old process removes its worktree,
  /// so the new one gets a worktree of its own.
  func switchProvider(to ref: CustomModelRef?) {
    customModel = ref

    if worktree != nil { worktree = Self.worktreeName() }

    start()
  }

  private static func worktreeName() -> String { "theseus-" + UUID().uuidString.prefix(8).lowercased() }

  /// A process that exited before its first prompt left nothing to resume, so it starts over like a failed start.
  func prepareSessionForSend() -> Task<Session, any Error>? {
    if startFailed || (!hasSent && session?.live?.isRunning == false) { start() }

    return starting
  }

  func confirmProjectTrust(_ folder: URL) async throws {
    guard !isClosed else { throw ProjectTrust.Declined() }

    try await ProjectTrust.confirm(folder, in: window)
    guard !isClosed else { throw ProjectTrust.Declined() }
  }

  /// Shows a conversation that already exists. Its history loads read-only, and the first send resumes it,
  /// unless its process is still running, as it is for a conversation whose window was closed.
  private func attach(_ session: Session) {
    display.session = session
    content.transcript.canFork = session.agent == nil
    hasSent = true
    starting = Task { session }
    restorableSessionId = session.id

    observeSession()
  }

  func setShown(_ isShown: Bool) {
    guard display.isShown != isShown else { return }

    display.isShown = isShown

    // Suggestions for a conversation nobody sees are model requests for nothing.
    if app.workspace.promptSuggestions, let live = session?.live, live.isRunning {
      Task {
        do {
          try await live.engine.setPromptSuggestionsPaused(!isShown)
        } catch {
          log.error("Could not pause prompt suggestions: \(error.localizedDescription)")
        }
      }
    }

    if isShown {
      historyRelease?.cancel()
      historyRelease = nil
      viewer.resume()
      guard let session else { return content.hidePicture() }

      app.workspace.retainHistory(session)

      if hasSent, session.live?.isRunning != true {
        loadHistory(session)
      } else {
        refresh()
      }
    } else {
      content.hidePicture()
      historyLoading?.cancel()
      historyLoading = nil
      display.isLoadingHistory = false
      content.transcript.isLoading = false
      streamingRefresh?.cancel()
      streamingRefresh = nil
      content.transcript.suspend()
      viewer.suspend()

      if let session, !isClosed { app.workspace.deferHistoryRelease(session) }
    }
  }

  /// Until the history is in, the transcript shows a spinner and the prompt reads as a reply with its picks, not as a new conversation.
  private func loadHistory(_ session: Session) {
    display.isLoadingHistory = true
    content.transcript.isLoading = true
    content.prompt.placeholder = String(localized: .conversationPlaceholderReply)
    showPicks(draftShortcode()?.shortcode)
    historyLoading = Task { [weak self, workspace = app.workspace] in
      do {
        try await workspace.loadHistory(session)
      } catch {
        if !Task.isCancelled { self?.report(error, as: String(localized: .conversationLoadFailed)) }
      }

      guard let self, !Task.isCancelled else { return }

      // A conversation started outside Theseus has no saved picks, so its next launch takes the ones its transcript recorded.
      if session.settings == SessionSettings(), session.owner == nil, session.live?.isRunning != true, session.agent == nil {
        do {
          try workspace.changeSettings(of: session) { $0 = SessionSettings(transcript: session.transcript, fallback: .lastChosen, models: InitializeInfo.Model.lastReported) }
        } catch {
          log.error("Could not save recorded settings: \(error.localizedDescription)")
        }
      }

      display.isLoadingHistory = false
      content.transcript.isLoading = false
      historyLoading = nil
    }
  }

  private func releaseHistory(_ session: Session) {
    historyRelease?.cancel()
    historyRelease = Task { [workspace = app.workspace] in await workspace.releaseHistory(session) }
  }

  private func observeSession() {
    keepCurrent(self) { [generation] controller in
      guard !controller.isClosed, controller.generation == generation else { return }

      if controller.display.isShown {
        controller.refresh()
      } else if controller.session?.live?.state == .idle {
        controller.viewer.finishDriving()
      }
    }

    keepCurrent(self) { [generation] controller in
      guard controller.generation == generation else { return }

      controller.refreshContext()
    }

    keepCurrent(self) { [generation] controller in
      guard !controller.isClosed, controller.generation == generation, controller.display.isShown else { return }

      _ = controller.session?.live?.streaming
      controller.scheduleStreamingRefresh()
    }
  }

  private func scheduleStreamingRefresh() {
    guard streamingRefresh == nil else { return }

    streamingRefresh = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(33))
      } catch {
        return
      }

      guard !Task.isCancelled, let self else { return }

      streamingRefresh = nil
      guard display.isShown, !display.isLoadingHistory, !isClosed, edit == nil, rewinding == nil, let session,
            session.transcriptRevision == renderedTranscriptRevision else { return }

      content.transcript.showStreaming(session.live?.streamingSnapshot.blocks ?? [])
    }
  }

  /// Lists what this conversation did in its window's Activity panel, while the panel shows and this is the conversation on screen.
  func feedActivity() {
    guard host.showsActivity, host.current === self else { return }

    host.activity.list(self)
    // The rows wait for the history, so the reader's place is found among all of them.
    guard session == nil || display.isShown && !display.isLoadingHistory else { return }

    host.activity.show(TranscriptInput(transcript: session?.transcript ?? Transcript(), folder: folder, attachedPaths: app.attachedPaths.all), projectName: project.lastPathComponent)
  }

  /// Updates the transcript and prompt after a change to the visible session.
  func refresh() {
    guard !isClosed, display.isShown, !display.isLoadingHistory, let session else { return }

    let live = session.live
    let owner = session.owner
    let requests = live?.pendingPermissions ?? []
    let busy = isBusy
    let isWaiting = session.activityState == .waiting

    markReadIfShown()
    viewer.follow(session, isBusy: busy)

    restorableSessionId = session.transcriptFile != nil || !session.transcript.turns.isEmpty ? session.id : nil

    if !sent.isEmpty {
      let echoed = Set(session.transcript.messages.compactMap(\.uuid))
      sent.removeAll { echoed.contains($0.uuid) }
    }

    // Another version of the prompt, or of one before it, took the edited turn away.
    if let edit, session.transcript.turns.first(where: { $0.id == edit.turn })?.promptId != edit.promptId { self.edit = nil }

    refreshPrompt(session, requests: requests, isBusy: busy)

    let pending = requests.map { PendingRequest(requestId: $0.requestId, toolUseId: $0.toolUseId) }
    let tasks = live?.taskList.tasks ?? TaskList(session.transcript).tasks
    var input = TranscriptInput(transcript: session.transcript, streaming: live?.streamingSnapshot.blocks ?? [], tasks: tasks, pending: pending, isLive: live?.isRunning == true || owner != nil || session.isAgentRunning, sent: sent, folder: folder, attachedPaths: app.attachedPaths.all)
    input.switchBack = modelFallback.map { ($0.fallback.itemId, $0.title) }
    let cut = edit ?? rewinding

    // A prompt being edited hides its turn and the ones after it, which run on until the edit is sent.
    if let cut { input = TranscriptInput(transcript: session.transcript.ending(beforeTurn: cut.turn), tasks: tasks, sent: sent, folder: folder, attachedPaths: app.attachedPaths.all) }

    busySince = busy ? busySince ?? .now : nil

    if let custom = session.customModel {
      let process = session.live.map(ObjectIdentifier.init)

      if localNetwork?.session != session.id || localNetwork?.process != process {
        do {
          localNetwork = (session.id, process, try app.workspace.modelServers.server(custom.serverId)?.isOnLocalNetwork == true)
        } catch {
          log.error("Reading model servers failed: \(error.localizedDescription)")
        }
      }

      input.isOnLocalNetwork = localNetwork?.isLocal == true
    }

    if let busySince, cut == nil {
      let turn = session.transcript.turns.last.flatMap { $0.status == .running ? $0 : nil }
      let text = requests.first.map(RequestKind.init) == .question ? String(localized: .conversationWaitingForAnswer) : activityLine(summary: live?.activity, isWaiting: isWaiting, isStreaming: live?.streamingSnapshot.blocks.isEmpty == false, transcript: session.transcript)
      input.activity = Activity(text: text, since: turn?.startedAt ?? busySince)
    }

    content.transcript.show(input, requests: cut == nil ? requests : [], projectName: project.lastPathComponent)
    feedActivity()
    content.hidePicture()
    renderedTranscriptRevision = session.transcriptRevision
    showFoundTurn()

    guard let live else { return }

    for issue in live.issues.dropFirst(loggedIssues) { log.error("\(issue)") }

    loggedIssues = live.issues.count
  }

  private func refreshPrompt(_ session: Session, requests: [PermissionRequest], isBusy: Bool) {
    let live = session.live
    let owner = session.owner

    // Stop is only for this app's own process. A subagent's prompt only shows what it runs with. An edit is sent, never stopped.
    content.prompt.isBusy = isBusy && owner == nil && session.agent == nil && edit == nil
    // The CLI resumes only on the transcript's newest branch, so an earlier version of a prompt takes no reply until it is edited.
    let showsEarlierVersion = session.transcript.earlierVersionTurn != nil && edit == nil
    content.prompt.isLocked = owner != nil || session.agent != nil || showsEarlierVersion
    content.prompt.bar.cancelEdit.isHidden = edit == nil
    content.transcript.canReply = owner == nil && !showsEarlierVersion
    content.transcript.canEdit = owner == nil
    content.transcript.canStep = owner == nil && !isBusy && sent.isEmpty && rewinding == nil

    let isBlank = owner == nil && session.transcript.turns.isEmpty && sent.isEmpty
    content.prompt.bar.usesWorktree = isBlank && !hasSent && session.agent == nil && canUseWorktree ? worktree != nil : nil

    if let agent = session.agent {
      content.prompt.placeholder = String(localized: .conversationPlaceholderAgent(type: agent.type ?? "general-purpose"))
    } else if owner != nil {
      content.prompt.placeholder = String(localized: .conversationPlaceholderRunningElsewhere)
    } else if showsEarlierVersion {
      content.prompt.placeholder = String(localized: .conversationPlaceholderEarlierVersion)
    } else {
      let asks = requests.contains { RequestKind($0) == .question }
      content.prompt.placeholder = isBlank ? newPlaceholder : String(localized: asks ? .conversationPlaceholderOwnAnswer : .conversationPlaceholderReply)
    }

    content.prompt.suggestion = owner == nil && !isBusy && requests.isEmpty && sent.isEmpty && edit == nil ? live?.promptSuggestion : nil

    if session.customModel == nil, let models = live?.initializeInfo?.models, models != InitializeInfo.Model.lastReported { InitializeInfo.Model.lastReported = models }

    showPicks(draftShortcode()?.shortcode)
  }

  private func refreshContext() {
    guard !isClosed, display.isShown, !display.isLoadingHistory else { return }

    let usage = session?.live?.contextUsage
    let context = ContextMeter(used: usage?.totalTokens ?? 0, max: usage?.maxTokens ?? 0)
    let compactEnabled = canCompact
    content.prompt.bar.context = context

    if let list = contextPopover.popover?.contentViewController as? MeterListController {
      list.rows = context.rows(usage?.categories ?? [])
      list.isActionEnabled = compactEnabled
    }
  }

  /// Also removes the worktree the blank session started in, with its branch, unless removing it would lose work.
  private func discard(_ session: Session) {
    Task { [worktree, project] in
      do {
        try await app.workspace.close(session)
        guard let worktree, let made = try await ClaudeWorktree.list(in: project).first(where: { $0.name == worktree }) else { return }

        try await made.removeIfUntouched(from: project)
      } catch let kept as ClaudeWorktree.Kept {
        let alert = NSAlert()
        alert.messageText = String(localized: .conversationWorktreeKept)
        alert.informativeText = String(localized: .conversationWorktreeKeptDetail(path: kept.path.path))

        guard !isClosed, let window else {
          alert.runModal()
          return
        }

        _ = await alert.beginSheetModal(for: window)
      } catch {
        log.error("Could not discard a blank session: \(error.localizedDescription)")
      }
    }
  }

  func report(_ error: any Error, as title: String) {
    showError(error, as: title, on: isClosed ? nil : window)
  }

  /// Opens a new conversation holding this one up to the message `messageId`.
  private func fork(at messageId: String) {
    guard let session else { return }

    Task {
      do {
        let forked = try await app.workspace.fork(session, at: messageId, configure: GeneralSettings.configureLaunch, authorize: confirmProjectTrust)

        // The window may have closed during the fork, which leaves `host` unusable.
        guard !isClosed else { return }

        app.showConversation(forked, in: host)
      } catch {
        guard !(error is ProjectTrust.Declined) else { return }

        report(error, as: String(localized: .conversationForkFailed))
      }
    }
  }

  // MARK: Commands

  /// Runs a code block in the bottom panel and, as the desktop app does, sends the finished command and its output to Claude as a prompt.
  @objc func runInTerminal(_ sender: CodeButtonsView) {
    let command = sender.block.code.trimmingCharacters(in: .whitespacesAndNewlines)

    host.runInTerminal(command, in: folder) { [weak self] output, status in
      guard let self, !isClosed, session?.owner == nil else { return }

      let escape = { (text: String) in text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
      let exit = status.flatMap { $0 == 0 ? nil : "<bash-exit-code>\($0)</bash-exit-code>" } ?? ""
      send("<bash-input>\(escape(command))</bash-input><bash-stdout>\(escape(output))</bash-stdout><bash-stderr></bash-stderr>\(exit)")
    }
  }

  /// A conversation with a turn whose process is free can compact, which the CLI's `/compact` does.
  var canCompact: Bool { !isBlank && session?.owner == nil && session?.agent == nil && !isBusy }

  /// Conversation > Compact and the context popover's Compact: summarizes the conversation so far to free its context.
  @objc func compactConversation(_ sender: Any?) {
    guard canCompact else { return NSSound.beep() }

    send("/compact")
  }

  /// Conversation > Focus Prompt: the prompt takes the keyboard.
  @objc func focusPrompt(_ sender: Any?) {
    content.window?.makeFirstResponder(content.prompt.textView)
  }

  /// The context ring's popover: how full the context is and what fills it, with Compact.
  @objc func showContext(_ sender: Any?) {
    let ring = content.prompt.bar.meter
    let list = MeterListController()
    list.action = MeterListAction(title: String(localized: .menuConversationCompact)) { [unowned self] in
      contextPopover.popover?.close()
      compactConversation(nil)
    }

    contextPopover.open(list) { popover in
      refreshContext()
      popover.show(relativeTo: ring.bounds, of: ring, preferredEdge: .minY)
    }
  }

  @objc func stopSession(_ sender: Any?) {
    guard let live = session?.live else { return }

    Task { [weak self] in
      do {
        try await live.interrupt()
      } catch {
        self?.report(error, as: String(localized: .conversationStopFailed))
      }
    }
  }

  /// Conversation > Allow and Deny answer the oldest permission request, as its card's buttons would.
  @objc func allowRequest(_ sender: Any?) {
    if !content.transcript.answerOldestRequest(allow: true) { NSSound.beep() }
  }

  @objc func denyRequest(_ sender: Any?) {
    content.transcript.answerOldestRequest(allow: false)
  }

  // MARK: History

  /// Keeps the history current while it shows. A pass that finds it hidden reads nothing, which ends the loop. The rows follow only
  /// what decides which sessions list and in what order; the cells on screen follow their own values, so a streaming session
  /// refreshes its row without filtering and sorting every session again.
  private func watchHistory() {
    historyWatch += 1
    keepCurrent(self) { [generation = historyWatch] controller in
      guard controller.historyWatch == generation, controller.showsHistory else { return }

      let history = controller.content.historyPage.history
      // Subagents list only under their session in the sidebar.
      let sessions = controller.app.workspace.projects.flatMap(\.sessions).filter { $0.agent == nil }
      let grouped = history.days(of: sessions)
      // Outside this observation, so the cells it configures are not observed with the rows.
      Task { @MainActor [weak controller] in
        history.show(sessions, grouped: grouped)
        controller?.watchHistoryCells()
      }
    }
  }

  /// Follows the values of the history cells on screen, from the rows the last `show` laid out.
  private func watchHistoryCells() {
    historyCellsWatch += 1
    keepCurrent(self) { [generation = historyCellsWatch] controller in
      guard controller.historyCellsWatch == generation, controller.showsHistory else { return }

      controller.content.historyPage.history.reconfigureVisible()
    }
  }

  /// Conversation > Show All History and Hide History, and Esc in the history.
  @objc func toggleHistory(_ sender: Any?) {
    showsHistory.toggle()
    window?.makeFirstResponder(showsHistory ? content.historyPage.history.outline : focusView)
    watchHistory()
  }

  func allowRow(_ sender: NSControl) {
    guard let (session, request) = content.historyPage.history.request(for: sender) else { return }

    session.answerPermission(request, allow: true)
  }

  func denyRow(_ sender: NSControl) {
    guard let (session, request) = content.historyPage.history.request(for: sender) else { return }

    session.answerPermission(request, allow: false)
  }

  func answerRow(_ sender: NSPopUpButton) {
    guard let answer = sender.selectedItem?.representedObject as? RowAnswer else { return }

    answer.session.answerQuestion(answer.request, answer.label)
  }

  /// A plan or several questions read in full in their own conversation.
  func reviewRow(_ sender: NSControl) {
    guard let picked = content.historyPage.history.session(for: sender) else { return }

    app.showConversation(picked)
  }

  // MARK: Agents

  /// An Agent call's row opens the subagent it started, which lists under this session.
  /// The session a prompt @-mentions, matched by title, in this project first.
  private func openMentioned(_ title: String) {
    let projects = app.workspace.projects.filter { $0.path == project } + app.workspace.projects.filter { $0.path != project }
    guard let mentioned = projects.lazy.flatMap(\.sessions).first(where: { $0.title == title || $0.rowTitle == title }) else {
      log.error("No session titled \(title)")
      return NSSound.beep()
    }

    app.showConversation(mentioned)
  }

  private func openAgent(_ toolUseId: String) {
    guard let agent = session?.children.first(where: { $0.agent?.toolUseId == toolUseId }) else {
      log.error("No subagent session for the Agent call \(toolUseId)")
      return NSSound.beep()
    }

    app.showConversation(agent, in: host)
  }

  // MARK: Model, effort and permission mode

  /// A running process takes picks once it has answered `initialize`. A stopped one takes them until a prompt is on its way, since its launch reads them then.
  var canPick: Bool {
    guard let session, session.owner == nil, session.agent == nil else { return false }

    return awaitsLaunch ? sent.isEmpty : session.live?.initializeInfo != nil
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if let valid = validatePick(menuItem) { return valid }

    switch menuItem.action {
    case #selector(stopSession(_:)):
      // As for the prompt's Stop: only this app's own process, not another owner's run or a subagent.
      return isBusy && session?.live != nil && session?.owner == nil && session?.agent == nil
    case #selector(focusPrompt(_:)):
      return session?.agent == nil && !showsHistory
    case #selector(compactConversation(_:)):
      return canCompact
    case #selector(allowRequest(_:)), #selector(denyRequest(_:)):
      let isQuestion = content.transcript.oldestRequestKind == .question
      let isAllow = menuItem.action == #selector(allowRequest(_:))
      menuItem.title = String(localized: isQuestion ? (isAllow ? .conversationMenuAnswer : .conversationMenuSkipQuestion) : (isAllow ? .menuConversationAllow : .menuConversationDeny))
      return content.transcript.oldestRequestKind != nil
    case #selector(toggleHistory(_:)):
      menuItem.title = String(localized: showsHistory ? .conversationMenuHideHistory : .menuConversationShowAllHistory)
      return true
    default:
      return true
    }
  }

  // MARK: Window

  /// A conversation on screen in the main window counts as read, also when a turn ends while it is there.
  func markReadIfShown() {
    guard let session, isShown, window?.isMainWindow == true else { return }

    do {
      try app.markRead(session)
    } catch {
      report(error, as: String(localized: .conversationMarkReadFailed))
    }
  }

  /// A web link shows its page in the Viewer and a path link its file; a folder opens in Finder. Command-click opens the link in its
  /// default app instead.
  func openLink(_ link: Any) -> Bool {
    let isCommand = NSApp.currentEvent?.modifierFlags.contains(.command) == true

    if let url = link as? URL, url.scheme == sessionLinkScheme {
      openMentioned(url.absoluteString.dropFirst(sessionLinkScheme.count + 1).removingPercentEncoding ?? "")
      return true
    }

    if let url = link as? URL, url.scheme == turnLinkScheme {
      if let turn = Int(url.absoluteString.dropFirst(turnLinkScheme.count + 1)) { showTurn(turn) }

      return true
    }

    if let url = link as? URL, url.absoluteString == switchBackLink {
      switchBackModel(nil)
      return true
    }

    if let url = link as? URL, url.absoluteString == localNetworkSettingsLink {
      NSWorkspace.shared.open(url)
      return true
    }

    guard let target = FilePaths.target(ofLink: link, in: folder) else {
      guard let web = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }

      ViewerLink.address(web).open(externally: isCommand, show: showInViewer, missing: showMissingLink)
      return true
    }

    let url = Self.file(ofLink: link, in: folder) ?? target
    ViewerLink.file(url, place: FilePaths.place(ofLink: link)).open(externally: isCommand, show: showInViewer, missing: showMissingLink)

    return true
  }

  private func showMissingLink(_ url: URL) {
    guard let window else { return }

    let alert = NSAlert()
    alert.messageText = String(localized: .conversationMissingLink(name: url.lastPathComponent))
    alert.informativeText = url.path
    alert.beginSheetModal(for: window)
  }

  // MARK: Viewer

  /// The folder relative addresses and paths resolve in, and a file page may read.
  var folder: URL { session?.workingDirectory ?? project }

  /// Shows a page or a file in the conversation's Viewer. The transcript's cards, `show_file`, the file browser and the Servers menu
  /// all come through here.
  func showInViewer(_ target: ViewerTarget) { viewer.show(target) }

  /// Loads a native artifact and shows its first Viewer tab, or else its first sidebar list, returning the newest build's errors.
  @discardableResult
  func showNative(_ folder: URL) async throws -> (loaded: LoadedExtension, errors: [CompilerDiagnostic]) {
    let loader = host.app.extensionLoader

    // Showing an artifact again after an edit restarts one that crashed.
    if loader.approval(of: folder) == .crashed { loader.setEnabled(true, folder, window: host.window) }

    let loaded = loader.load(folder)

    // The first tab shows the build's progress; an artifact with no tab closes it once it loads.
    if loaded.contents?.tabs.isEmpty != true { viewer.show(loader.address(of: loaded.folder, mount: ""), title: loaded.name) }

    return try await loader.withSettled(loaded) { errors in
      guard let contents = loaded.contents else { throw ToolFailure("The artifact did not load.") }

      if contents.tabs.isEmpty, let first = contents.lists.first { host.split.showSidebar(.extensionList(loader.address(of: loaded.folder, list: first.id))) }

      return (loaded, errors)
    }
  }

  /// Scrolls the transcript to a turn and brings the conversation's window forward, for a Viewer item's Show in Conversation.
  func showTurn(_ turn: Int) {
    showsHistory = false
    content.transcript.showTurn(turn)
    host.window?.makeKeyAndOrderFront(nil)
  }

  /// Shows a turn a search found, with `query` in the Find bar, once the history is read.
  func showFound(turn: Int, query: String?) {
    foundTurn = (turn, query)
    showsHistory = false
    host.window?.makeKeyAndOrderFront(nil)
    showFoundTurn()
  }

  private func showFoundTurn() {
    guard let (turn, query) = foundTurn, !display.isLoadingHistory, content.transcript.hasTurn(turn) else { return }

    foundTurn = nil
    content.transcript.showTurn(turn)

    if let query { content.transcript.find(query, from: turn) }
  }

  /// What takes a menu command or a targetless button's action while this conversation is on screen: the conversation, or its Viewer.
  func target(forAction action: Selector) -> AnyObject? {
    [self, viewer].first { $0.responds(to: action) }
  }

  /// The window is closing. A conversation that has run a turn keeps its process; one that never sent a prompt is discarded.
  func close() {
    isClosed = true
    setShown(false)
    if let session { releaseHistory(session) }

    viewer.close(discarding: !hasSent)

    Task {
      await sending?.value
      guard !hasSent, let starting else { return }

      // A failed start has already put up its own alert.
      do {
        let session = try await starting.value
        discard(session)
      } catch {}
    }
  }
}
