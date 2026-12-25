import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Observation
import TheseusCore
import TheseusUI

/// One conversation, shown in its host's window while it is the host's current one.
@MainActor
package final class ConversationController: NSObject, NSMenuItemValidation {
  package let project: URL
  /// The window the conversation belongs to, which can change when it moves to a new window.
  package unowned var host: any ConversationHost
  package let content = ConversationView()
  package private(set) lazy var conversation = Conversation(workspace: host.workspace, project: project, attachedPaths: host.attachedPaths, configure: SessionOptions.configureLaunch, authorize: { [weak self] folder in
    guard let self else { throw TrustDeclined() }

    try await confirmProjectTrust(folder)
  }, worktreeKept: { [weak self] kept in await Self.showKept(kept, on: self?.window) })
  package var session: Session? { conversation.session }
  /// Whether the custom model's server needs Local Network access, read once for each process, which reads the server list as it launches.
  private var localNetwork: (session: String, process: ObjectIdentifier?, isLocal: Bool)?
  /// The project folder a new conversation's session is filed in when it starts.
  package var folderId: String? {
    get { conversation.folderId }
    set { conversation.folderId = newValue }
  }
  var sending: Task<Void, Never>? { conversation.sending }
  var sent: [SentPrompt] { conversation.sent }
  package var edit: PromptEdit? { conversation.edit }
  package var rewinding: PromptEdit? { conversation.rewinding }
  private var isClosed: Bool { conversation.isClosed }
  /// When the session last went from idle to busy, which the activity timer counts from until the turn has a date.
  private var busySince: Date?
  /// How many of the session's issues are already in the log.
  private var loggedIssues = 0
  private let contextPopover = ControlPopover()
  /// The Viewer the host made for the conversation, nil for a host without one.
  package private(set) lazy var viewerPane = host.makeViewer(for: self)
  /// The Viewer waits for an existing conversation's history, whose calls place the pages the user opened.
  private var historyLoading: Task<Void, Never>?
  /// The turn a search result asked for, shown once the history is on screen.
  private var foundTurn: (turn: Int, query: String?)?
  /// The lens last shown that was not the whole transcript, which `toggleLens` goes back to.
  package private(set) var lastLens = TranscriptLens.diffs
  private var historyRelease: Task<Void, Never>?
  private var streamingRefresh: Task<Void, Never>?
  private var renderedTranscriptRevision: Int?
  /// Whether the start screen is up, which reads the handoffs again each time it goes from down to up.
  private var showsStart = false
  private var handoffLoad: Task<Void, Never>?
  private var commandLoad: Task<Void, Never>?
  /// What the Commands panel was last read from, so a change to neither reads nothing again.
  private var commandSources: (snapshot: SkillSnapshot, bookmarks: [ItemLink])?
  @Observable fileprivate final class Display {
    var isShown = false
    var isLoadingHistory = false
  }

  private let display = Display()
  private lazy var history = HistoryPageController(page: content.historyPage, sessions: { [unowned self] in host.historySessions }, showPage: { [content] in content.showsHistory = $0 }, showConversation: { [unowned self] in host.showConversation($0, here: false) })
  private lazy var links = ConversationLinks(conversation: conversation, workspace: host.workspace, window: { [unowned self] in window }, show: { [unowned self] in host.open($0, for: self) }, showTurn: { [unowned self] in showTurn($0) }, switchBack: { [unowned self] in switchBackModel(nil) }, showConversation: { [unowned self] in host.showConversation($0, here: false) }, showShell: { [unowned self] in host.showShell?($0) })
  /// The session id a relaunch reopens the window with: a conversation is worth restoring by its id once it has a turn.
  package private(set) var restorableSessionId: String? {
    didSet { if restorableSessionId != oldValue { host.restorableSessionChanged() } }
  }

  package var window: NSWindow? { isClosed ? nil : host.window }
  package var isShown: Bool { !isClosed && host.current === self }
  /// A conversation that has not sent a prompt, which New Conversation returns to.
  package var isBlank: Bool { conversation.isBlank }
  /// A subagent's conversation has no prompt.
  package var focusView: NSView { session?.agent == nil ? content.prompt.textView : content.transcript.textView }
  private var isBusy: Bool { session?.isBusyInConversation == true }

  /// What the breadcrumbs name: History while its page covers the conversation.
  package var conversationTitle: String {
    if showsHistory { return String(localized: .historyTitle) }

    return session?.rowTitle ?? String(localized: .conversationNew)
  }

  package var showsHistory: Bool {
    get { history.isShown }
    set { history.isShown = newValue }
  }

  /// A new conversation's placeholder, unless its host asks its own question there.
  private var newPlaceholder: String { host.blankPlaceholder ?? String(localized: .conversationPlaceholderNew) }

  /// A blank conversation when `session` is nil, which starts its process at once; otherwise that session's conversation.
  package init(host: any ConversationHost, session existing: Session?) {
    self.host = host
    project = host.project
    super.init()

    content.prompt.placeholder = newPlaceholder
    content.prompt.onSend = { [unowned self] in send() }
    content.prompt.editor.commands = { [unowned self] in commandSnapshot }
    content.prompt.onStop = { [unowned self] in stopSession(nil) }
    content.prompt.onDraftChange = { [unowned self] text in
      host.drafts.setText(text, for: conversation.draftKey)

      showPicks(takeShortcode()?.shortcode)
    }
    content.prompt.onAttachmentsChange = { [unowned self] attachments in host.drafts.setAttachments(attachments, for: conversation.draftKey) }
    // A card answers after its fade, which can end after the window closed.
    content.transcript.cards.onDecision = { [weak self] request, decision in self?.session?.live?.respond(to: request, with: decision) }
    wire(content.transcript)
    content.transcript.cards.onReply = { [unowned self] text in send(text) }
    content.transcript.onOpenAgent = { [unowned self] toolUseId in openAgent(toolUseId) }
    content.transcript.onFork = { [unowned self] messageId in fork(at: messageId) }
    content.transcript.onEdit = { [unowned self] turn, messageId, prompt in beginEdit(of: turn, resumingAt: messageId, prompt: prompt) }
    content.transcript.onShowVersion = { [unowned self] promptId in showVersion(promptId) }
    content.prompt.onCancel = { [unowned self] in
      guard edit != nil else { return false }

      cancelEdit(nil)
      return true
    }
    content.transcript.cards.onCloseNextStep = { [unowned self] in session?.dismissAsk() }
    // Stopping the turn keeps the queued prompts, which the CLI then runs.
    content.transcript.cards.onSendNow = { [unowned self] in stopSession(nil) }
    content.transcript.cards.onEditQueued = { [unowned self] in editQueued() }
    content.startScreen.onOpen = { [unowned self] in host.open(.file($0), for: self) }
    content.startScreen.onSend = { [unowned self] in send($0) }
    content.startScreen.favoriteStore = host.favoritePrompts
    content.startScreen.bookmarkStore = host.commandBookmarks
    content.startScreen.project = project
    content.startScreen.promptView = content.prompt.textView
    keepCurrent(self) { controller in
      guard !controller.isClosed, let store = controller.host.commandBookmarks else { return }

      controller.loadCommands(controller.commandSnapshot, bookmarks: store.bookmarks)
    }
    content.transcript.favorites = host.favoritePrompts
    keepCurrent(self) { controller in
      guard !controller.isClosed else { return }

      let favorites = controller.host.favoritePrompts?.all ?? []
      controller.content.startScreen.favorites = controller.showsStart ? favorites : []
    }
    content.prompt.bar.worktree.target = self
    content.prompt.bar.worktree.action = #selector(toggleWorktree(_:))
    content.prompt.bar.meter.target = self
    content.prompt.bar.meter.action = #selector(showContext(_:))
    content.prompt.bar.usage.action = #selector(PlanUsageActions.showPlanUsage(_:))
    keepCurrent(self) { controller in
      guard !controller.isClosed else { return }

      controller.content.prompt.bar.plan = controller.host.planMeter
    }

    wirePicks()
    keepCurrent(self) { controller in
      let picked = controller.session?.transcriptLevel.flatMap(TranscriptLevel.init)
      let level = picked ?? controller.host.transcriptLevel(in: controller.project)
      controller.content.prompt.bar.picksTranscript = picked != nil

      if controller.content.transcript.level != level { controller.content.transcript.level = level }
    }
    keepCurrent(self) { controller in
      let lens = controller.savedLens

      if lens != .transcript { controller.lastLens = lens }

      if controller.content.transcript.lens != lens { controller.content.transcript.lens = lens }

      controller.content.prompt.bar.lens = lens
    }

    content.historyPage.history.outline.onEscape = { [unowned self] in toggleHistory(nil) }

    if let existing {
      attach(existing)
    } else {
      start()
    }

    let draft = host.drafts[conversation.draftKey]
    content.prompt.draft = draft.text
    content.prompt.attachments = draft.attachments
  }

  /// Links, file rows and page cards in this conversation's transcript open here.
  private func wire(_ transcript: TranscriptView) {
    transcript.onLink = { [unowned self] link in openLink(link) }
    transcript.cards.onOpenPage = { [unowned self] address in host.open(.page(address), for: self) }
    transcript.onOpenFile = { [unowned self] path in host.open(.file(FilePaths.resolve(path, in: folder)), for: self) }
    transcript.fileOfLink = { [unowned self] link in ConversationLinks.file(ofLink: link, in: folder) }
    transcript.fileItems = host.fileItems(for: transcript, of: self)
  }

  // MARK: Session

  /// Starts the `claude` process. A failed start is reported once, and the next send tries again.
  package func start() {
    loggedIssues = 0
    conversation.start { [self] result, generation in
      switch result {
      case .success(let session):
        // New Conversation from a folder can pick the folder after the launch captured it.
        if session.folderId != folderId {
          do {
            try host.workspace.setFolder(folderId, for: [session])
          } catch {
            showError(error, as: String(localized: .sidebarFolderFailed), on: window)
          }
        }

        if display.isShown { host.workspace.retainHistory(session) } else { releaseHistory(session) }

        observeSession()
      case .failure(let error):
        guard !(error is TrustDeclined) else { return }

        report(error, as: String(localized: .conversationStartFailed))
        guard !isClosed, conversation.generation == generation else { return }

        showPicks(draftShortcode()?.shortcode)
      }
    }
  }

  /// The CLI makes the worktree as its process starts, so turning it on or off starts the blank conversation over.
  @objc private func toggleWorktree(_ sender: Any?) {
    guard conversation.toggleWorktree() else { return }

    content.prompt.bar.usesWorktree = conversation.worktree != nil
    start()
  }

  /// Starts the blank conversation's process over on `ref`, or on Claude when nil.
  func switchProvider(to ref: CustomModelRef?) {
    guard conversation.switchProvider(to: ref) else { return }

    start()
  }

  func prepareSessionForSend() -> Task<Session, any Error>? {
    if conversation.needsStart { start() }

    return conversation.starting
  }

  private static func showKept(_ kept: ClaudeWorktree.Kept, on window: NSWindow?) async {
    let alert = NSAlert()
    alert.messageText = String(localized: .conversationWorktreeKept)
    alert.informativeText = String(localized: .conversationWorktreeKeptDetail(path: kept.path.path))

    guard let window else {
      alert.runModal()
      return
    }

    _ = await alert.beginSheetModal(for: window)
  }

  package func confirmProjectTrust(_ folder: URL) async throws {
    guard !isClosed else { throw TrustDeclined() }

    try await host.confirmTrust(folder)
    guard !isClosed else { throw TrustDeclined() }
  }

  /// Shows a conversation that already exists. Its history loads read-only, and the first send resumes it,
  /// unless its process is still running, as it is for a conversation whose window was closed.
  private func attach(_ session: Session) {
    conversation.attach(session)
    content.transcript.canFork = session.agent == nil
    content.transcript.favorites = session.agent == nil ? host.favoritePrompts : nil
    restorableSessionId = session.id

    observeSession()
  }

  package func setShown(_ isShown: Bool) {
    guard display.isShown != isShown else { return }

    display.isShown = isShown

    // Suggestions for a conversation nobody sees are model requests for nothing.
    if host.workspace.promptSuggestions, let live = session?.live, live.isRunning {
      Task {
        do {
          try await live.engine.setPromptSuggestionsPaused(!isShown)
        } catch {
          log.error("Could not pause prompt suggestions: \(error.localizedDescription, privacy: .public)")
        }
      }
    }

    refreshStartScreen()

    if isShown {
      historyRelease?.cancel()
      historyRelease = nil
      guard let session else { return content.hidePicture() }

      host.workspace.retainHistory(session)

      if conversation.hasSent, session.live?.isRunning != true {
        loadHistory()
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
      viewerPane?.suspend()

      if let session, !isClosed { host.workspace.deferHistoryRelease(session) }
    }
  }

  /// Until the history is in, the transcript shows a spinner and the prompt reads as a reply with its picks, not as a new conversation.
  private func loadHistory() {
    display.isLoadingHistory = true
    content.transcript.isLoading = true
    content.prompt.placeholder = String(localized: .conversationPlaceholderReply)
    showPicks(draftShortcode()?.shortcode)
    historyLoading = Task { [weak self, conversation] in
      do {
        try await conversation.loadHistory()
      } catch {
        if !Task.isCancelled { self?.report(error, as: String(localized: .conversationLoadFailed)) }
      }

      guard let self, !Task.isCancelled else { return }

      display.isLoadingHistory = false
      content.transcript.isLoading = false
      historyLoading = nil
    }
  }

  private func releaseHistory(_ session: Session) {
    historyRelease?.cancel()
    historyRelease = Task { [workspace = host.workspace] in await workspace.releaseHistory(session) }
  }

  private func observeSession() {
    let generation = conversation.generation

    keepCurrent(self) { controller in
      guard !controller.isClosed, controller.conversation.generation == generation else { return }

      if controller.display.isShown {
        controller.refresh()
      } else if controller.session?.live?.state == .idle {
        controller.viewerPane?.finishDriving()
      }
    }

    keepCurrent(self) { controller in
      guard controller.conversation.generation == generation else { return }

      controller.refreshContext()
    }

    keepCurrent(self) { controller in
      guard !controller.isClosed, controller.conversation.generation == generation, controller.display.isShown else { return }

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

  /// Updates the transcript and prompt after a change to the visible session.
  package func refresh() {
    refreshStartScreen()
    guard !isClosed, display.isShown, !display.isLoadingHistory, let session else { return }

    let live = session.live
    let owner = session.owner
    let requests = live?.pendingPermissions ?? []
    let busy = isBusy
    let isWaiting = session.activityState == .waiting

    markReadIfShown()
    viewerPane?.follow(session, isBusy: busy)

    restorableSessionId = session.transcriptFile != nil || !session.transcript.turns.isEmpty ? session.id : nil

    conversation.syncWithTranscript()
    refreshPrompt(session, requests: requests, isBusy: busy)

    let pending = requests.map { PendingRequest(requestId: $0.requestId, toolUseId: $0.toolUseId) }
    let tasks = live?.taskList.tasks ?? TaskList(session.transcript).tasks
    var input = TranscriptInput(transcript: session.transcript, streaming: live?.streamingSnapshot.blocks ?? [], tasks: tasks, pending: pending, isLive: live?.isRunning == true || owner != nil || session.isAgentRunning, sent: sent, folder: folder, attachedPaths: host.attachedPaths.byPrompt)
    input.switchBack = conversation.modelFallback.map { ($0.fallback.itemId, $0.title) }
    let cut = edit ?? rewinding

    // A prompt being edited hides its turn and the ones after it, which run on until the edit is sent.
    if let cut { input = TranscriptInput(transcript: session.transcript.ending(beforeTurn: cut.turn), tasks: tasks, sent: sent, folder: folder, attachedPaths: host.attachedPaths.byPrompt) }

    busySince = busy ? busySince ?? .now : nil

    if let custom = session.customModel {
      let process = session.live.map(ObjectIdentifier.init)

      if localNetwork?.session != session.id || localNetwork?.process != process { localNetwork = (session.id, process, host.modelServers.server(custom.serverId)?.isOnLocalNetwork == true) }

      input.isOnLocalNetwork = localNetwork?.isLocal == true
    }

    if let busySince, cut == nil {
      let turn = session.transcript.turns.last.flatMap { $0.status == .running ? $0 : nil }
      let text = requests.first.map(RequestKind.init) == .question ? String(localized: .conversationWaitingForAnswer) : activityLine(summary: live?.activity, isWaiting: isWaiting, isStreaming: live?.streamingSnapshot.blocks.isEmpty == false, transcript: session.transcript)
      input.activity = Activity(text: text, since: turn?.startedAt ?? busySince)
    }

    content.transcript.show(input, requests: cut == nil ? requests : [], projectName: project.lastPathComponent)
    content.hidePicture()
    renderedTranscriptRevision = session.transcriptRevision
    showFoundTurn()

    guard let live else { return }

    for issue in live.issues.dropFirst(loggedIssues) { log.error("\(issue, privacy: .public)") }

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
    content.transcript.cards.canReply = owner == nil && !showsEarlierVersion
    content.transcript.canEdit = owner == nil
    content.transcript.canStep = owner == nil && !isBusy && sent.isEmpty && rewinding == nil

    let isBlank = owner == nil && session.transcript.turns.isEmpty && sent.isEmpty
    content.prompt.bar.usesWorktree = isBlank && !conversation.hasSent && session.agent == nil && conversation.canUseWorktree ? conversation.worktree != nil : nil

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

  package func report(_ error: any Error, as title: String) {
    showError(error, as: title, on: isClosed ? nil : window)
  }

  /// The running process's commands, or what the CLI last reported for the project before this conversation's process starts. The
  /// process reports its loadable skills only with context usage, so until then the saved ones stand in. The prompt's slash menu and
  /// the start screen's Commands panel both read it.
  private var commandSnapshot: SkillSnapshot {
    guard let live = session?.live, !live.commands.isEmpty else { return SkillSnapshot.load(for: project) ?? SkillSnapshot(loadable: [], commands: []) }

    let loadable = live.contextUsage?.skills?.skillFrontmatter ?? SkillSnapshot.load(for: project)?.loadable ?? []
    return SkillSnapshot(loadable: loadable, commands: live.commands.map(SkillSnapshot.Command.init))
  }

  /// Opens a new conversation holding this one up to the message `messageId`.
  private func fork(at messageId: String) {
    guard let session else { return }

    Task {
      do {
        let forked = try await host.workspace.fork(session, at: messageId, configure: SessionOptions.configureLaunch, authorize: confirmProjectTrust)

        // The window may have closed during the fork, which leaves `host` unusable.
        guard !isClosed else { return }

        host.showConversation(forked, here: true)
      } catch {
        guard !(error is TrustDeclined) else { return }

        report(error, as: String(localized: .conversationForkFailed))
      }
    }
  }

  // MARK: Start

  /// A blank conversation on screen, in a host that asks for it, shows the favorite prompts, the bookmarked commands and the handoffs
  /// found at its roots, the last two read off the main actor each time it comes up. Anything sent takes it down.
  private func refreshStartScreen() {
    let wanted = host.showsStartScreen && !isClosed && display.isShown && !display.isLoadingHistory && isBlank && sent.isEmpty && session?.agent == nil && session?.owner == nil
    guard wanted != showsStart else { return }

    showsStart = wanted
    handoffLoad?.cancel()
    handoffLoad = nil
    content.startScreen.handoffs = []
    content.startScreen.favorites = wanted ? host.favoritePrompts?.all ?? [] : []
    commandLoad?.cancel()
    commandLoad = nil
    commandSources = nil
    content.startScreen.commands = []
    content.startScreen.catalog = []
    guard wanted else { return }

    if let store = host.commandBookmarks { loadCommands(commandSnapshot, bookmarks: store.bookmarks) }

    let roots = [project] + host.workspace.addedFolders(for: project)
    handoffLoad = Task { [weak self] in
      let found = await Handoff.find(in: roots)
      guard let self, !Task.isCancelled else { return }

      handoffLoad = nil
      content.startScreen.handoffs = found
    }
  }

  /// Reads the catalog off the main actor and shows the commands Browse… lists and the project's bookmarked ones, while the start screen
  /// is up and `snapshot` or `bookmarks` changed since the last read. A newer read cancels an older one.
  private func loadCommands(_ snapshot: SkillSnapshot, bookmarks: [ItemLink]) {
    guard showsStart else { return }

    if let commandSources, commandSources.snapshot == snapshot, commandSources.bookmarks == bookmarks { return }

    commandSources = (snapshot, bookmarks)
    commandLoad?.cancel()
    commandLoad = Task { [weak self, project] in
      let commands = await Task.detached { SkillCatalog.commands(from: snapshot, project: project) }.value
      guard let self, !Task.isCancelled else { return }

      commandLoad = nil
      content.startScreen.catalog = commands
      content.startScreen.commands = BookmarkedCommand.rows(bookmarks, skills: commands, project: project)
    }
  }

  // MARK: Commands

  /// Runs a code block in the host's terminal and, as the desktop app does, sends the finished command and its output to Claude as a
  /// prompt.
  @objc func runInTerminal(_ sender: CodeButtonsView) {
    guard let runCommand = host.runCommand else { return NSSound.beep() }

    let command = sender.block.code.trimmingCharacters(in: .whitespacesAndNewlines)

    runCommand(command, folder) { [weak self] output, status in
      guard let self, !isClosed, session?.owner == nil else { return }

      send(ShellRun.prompt(command: command, output: output, status: status))
    }
  }

  /// A conversation with a turn whose process is free can compact, which the CLI's `/compact` does.
  var canCompact: Bool { !isBlank && session?.owner == nil && session?.agent == nil && !isBusy }

  /// Conversation > Compact and the context popover's Compact: summarizes the conversation so far to free its context.
  @objc package func compactConversation(_ sender: Any?) {
    guard canCompact else { return NSSound.beep() }

    send("/compact")
  }

  /// Conversation > Focus Prompt: the prompt takes the keyboard.
  @objc package func focusPrompt(_ sender: Any?) {
    content.window?.makeFirstResponder(content.prompt.textView)
  }

  /// The context gauge's popover: how full the context is and what fills it, with Compact.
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

  @objc package func stopSession(_ sender: Any?) {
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
  @objc package func allowRequest(_ sender: Any?) {
    if !content.transcript.cards.answerOldestRequest(allow: true) { NSSound.beep() }
  }

  @objc package func denyRequest(_ sender: Any?) {
    content.transcript.cards.answerOldestRequest(allow: false)
  }

  // MARK: History

  /// Conversation > Show All History and Hide History, and Esc in the history.
  @objc package func toggleHistory(_ sender: Any?) {
    showsHistory.toggle()
    window?.makeFirstResponder(showsHistory ? content.historyPage.history.outline : focusView)
    history.watch()
  }

  // MARK: Agents

  /// An Agent call's row opens the subagent it started, which lists under this session.
  private func openAgent(_ toolUseId: String) {
    guard let agent = session?.children.first(where: { $0.agent?.toolUseId == toolUseId }) else {
      log.error("No subagent session for the Agent call \(toolUseId, privacy: .public)")
      return NSSound.beep()
    }

    host.showConversation(agent, here: true)
  }

  // MARK: Menus

  package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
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
      let isQuestion = content.transcript.cards.oldestRequestKind == .question
      let isAllow = menuItem.action == #selector(allowRequest(_:))
      menuItem.title = String(localized: isQuestion ? (isAllow ? .conversationMenuAnswer : .conversationMenuSkipQuestion) : (isAllow ? .menuConversationAllow : .menuConversationDeny))
      return content.transcript.cards.oldestRequestKind != nil
    case #selector(toggleHistory(_:)):
      menuItem.title = String(localized: showsHistory ? .conversationMenuHideHistory : .menuConversationShowAllHistory)
      return true
    default:
      return true
    }
  }

  // MARK: Window

  /// A conversation on screen in the main window counts as read, also when a turn ends while it is there.
  package func markReadIfShown() {
    guard let session, isShown, window?.isMainWindow == true else { return }

    do {
      try host.markRead(session)
    } catch {
      report(error, as: String(localized: .conversationMarkReadFailed))
    }
  }

  /// Opens a link from this conversation's transcript, or from a preview of it.
  package func openLink(_ link: Any) -> Bool { links.open(link) }

  // MARK: Viewer

  /// The folder relative addresses and paths resolve in, and a file page may read.
  package var folder: URL { conversation.folder }

  /// The lens the transcript shows.
  package var lens: TranscriptLens { content.transcript.lens }
  /// The lens saved with the conversation's session, which the transcript follows.
  package var savedLens: TranscriptLens { session?.transcriptLens.flatMap(TranscriptLens.init) ?? .transcript }

  /// Shows the transcript through `lens` and saves the choice with the conversation. A conversation with no session yet has no turns
  /// to look at.
  package func setLens(_ lens: TranscriptLens) {
    guard let session else { return NSSound.beep() }

    do {
      try host.workspace.setTranscriptLens(lens == .transcript ? nil : lens.rawValue, of: session)
    } catch {
      return report(error, as: String(localized: .conversationLensFailed))
    }

    content.transcript.lens = lens
  }

  /// Flips between the whole transcript and the lens last shown.
  package func toggleLens() { setLens(lens == .transcript ? lastLens : .transcript) }

  /// Scrolls the whole transcript to a turn and brings the conversation's window forward, for a lens heading or a Viewer item's Show
  /// in Conversation.
  package func showTurn(_ turn: Int) {
    showsHistory = false

    if lens != .transcript { setLens(.transcript) }

    content.transcript.showTurn(turn)
    host.window?.makeKeyAndOrderFront(nil)
  }

  /// Shows a turn a search found in the whole transcript, with `query` in the Find bar, once the history is read.
  package func showFound(turn: Int, query: String?) {
    foundTurn = (turn, query)
    showsHistory = false

    if lens != .transcript { setLens(.transcript) }

    host.window?.makeKeyAndOrderFront(nil)
    showFoundTurn()
  }

  private func showFoundTurn() {
    guard let (turn, query) = foundTurn, !display.isLoadingHistory, content.transcript.hasTurn(turn) else { return }

    foundTurn = nil
    content.transcript.showTurn(turn)

    if let query { content.transcript.find(query, from: turn) }
  }

  /// What takes a menu command or a targetless button's action while this conversation is on screen: the conversation, its Viewer,
  /// the commands for the artifact it shows, or its history page.
  package func target(forAction action: Selector) -> AnyObject? {
    ([self] + (viewerPane?.responders ?? []) + [history]).first { $0.responds(to: action) }
  }

  /// The window is closing. A conversation that has run a turn keeps its process; one that never sent a prompt is discarded.
  package func close() {
    conversation.close()
    setShown(false)
    if let session { releaseHistory(session) }
  }
}
