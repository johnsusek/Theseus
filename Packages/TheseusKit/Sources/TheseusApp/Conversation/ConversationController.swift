import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Observation
import TheseusCore
import TheseusUI

/// One conversation, shown in its project's window beside the sidebar while it is the window's current one.
@MainActor
final class ConversationController: NSObject, NSMenuItemValidation {
  let project: URL
  let services: AppServices
  /// The window the conversation belongs to, which can change when it moves to a new window.
  unowned var host: ProjectWindowController
  let content = ConversationView()
  private(set) lazy var conversation = Conversation(workspace: services.workspace, project: project, attachedPaths: services.sessionStores.attachedPaths, configure: GeneralSettings.configureLaunch, authorize: { [weak self] folder in
    guard let self else { throw ProjectTrust.Declined() }

    try await confirmProjectTrust(folder)
  }, worktreeKept: { [weak self] kept in await Self.showKept(kept, on: self?.window) })
  var session: Session? { conversation.session }
  /// Whether the custom model's server needs Local Network access, read once for each process, which reads the server list as it launches.
  private var localNetwork: (session: String, process: ObjectIdentifier?, isLocal: Bool)?
  /// The project folder a new conversation's session is filed in when it starts.
  var folderId: String? {
    get { conversation.folderId }
    set { conversation.folderId = newValue }
  }
  var sending: Task<Void, Never>? { conversation.sending }
  var sent: [SentPrompt] { conversation.sent }
  var edit: PromptEdit? { conversation.edit }
  var rewinding: PromptEdit? { conversation.rewinding }
  private var isClosed: Bool { conversation.isClosed }
  /// When the session last went from idle to busy, which the activity timer counts from until the turn has a date.
  private var busySince: Date?
  /// How many of the session's issues are already in the log.
  private var loggedIssues = 0
  private let contextPopover = ControlPopover()
  private(set) lazy var viewer = Viewer(conversation: self, services: services)
  /// The Viewer waits for an existing conversation's history, whose calls place the pages the user opened.
  private var historyLoading: Task<Void, Never>?
  /// The turn a search result asked for, shown once the history is on screen.
  private var foundTurn: (turn: Int, query: String?)?
  /// The rows opened in the Activity panel and the reader's place there, kept while the panel lists another conversation or is closed.
  var activityPlace: TranscriptView.Place?
  /// The right panel shows the Activity list in place of the Viewer while this conversation is on screen. A new conversation starts
  /// as its window's panel shows.
  lazy var panelShowsActivity = host.isProject && host.panelShowsActivity
  private var historyRelease: Task<Void, Never>?
  private var streamingRefresh: Task<Void, Never>?
  private var renderedTranscriptRevision: Int?
  @Observable fileprivate final class Display {
    var isShown = false
    var isLoadingHistory = false
  }

  private let display = Display()
  private let history: HistoryPageController
  private lazy var links = ConversationLinks(conversation: conversation, workspace: services.workspace, window: { [unowned self] in window }, show: { [unowned self] in showInViewer($0) }, showTurn: { [unowned self] in showTurn($0) }, switchBack: { [unowned self] in switchBackModel(nil) }, showConversation: { [services] in services.windows.showConversation($0) }, showShell: { [unowned self] in host.panel.showShell(toolUseId: $0) })
  /// The session id a relaunch reopens the window with: a conversation is worth restoring by its id once it has a turn.
  private(set) var restorableSessionId: String? {
    didSet { if restorableSessionId != oldValue { services.windows.saveWindows() } }
  }

  var window: NSWindow? { isClosed ? nil : host.window }
  var isShown: Bool { !isClosed && host.current === self }
  /// A conversation that has not sent a prompt, which New Conversation returns to.
  var isBlank: Bool { conversation.isBlank }
  /// A subagent's conversation has no prompt.
  var focusView: NSView { session?.agent == nil ? content.prompt.textView : content.transcript.textView }
  private var isBusy: Bool { session?.isBusyInConversation == true }

  /// What the breadcrumbs name: History while its page covers the conversation.
  var conversationTitle: String {
    if showsHistory { return String(localized: .historyTitle) }

    return session?.rowTitle ?? String(localized: .conversationNew)
  }

  var showsHistory: Bool {
    get { history.isShown }
    set { history.isShown = newValue }
  }

  /// A new conversation's placeholder; in the panel of an applet with no Swift files yet, the question that starts it.
  private var newPlaceholder: String {
    if case .appletPanel = host.style, AppletSources.files(in: project).isEmpty { return String(localized: .appletPanelPlaceholder) }

    return String(localized: .conversationPlaceholderNew)
  }

  /// A blank conversation when `session` is nil, which starts its process at once; otherwise that session's conversation.
  init(services: AppServices, host: ProjectWindowController, session existing: Session?) {
    self.services = services
    self.host = host
    project = host.project
    history = HistoryPageController(page: content.historyPage, workspace: services.workspace, showPage: { [content] in content.showsHistory = $0 }, showConversation: { [services] in services.windows.showConversation($0) })
    super.init()

    content.prompt.placeholder = newPlaceholder
    content.prompt.onSend = { [unowned self] in send() }
    // The running process's commands, or what the CLI last reported for the project before this conversation's process starts. The
    // process reports its loadable skills only with context usage, so until then the saved ones stand in.
    content.prompt.editor.commands = { [unowned self] in
      guard let live = session?.live, !live.commands.isEmpty else { return SkillSnapshot.load(for: project) ?? SkillSnapshot(loadable: [], commands: []) }

      let loadable = live.contextUsage?.skills?.skillFrontmatter ?? SkillSnapshot.load(for: project)?.loadable ?? []
      return SkillSnapshot(loadable: loadable, commands: live.commands.map(SkillSnapshot.Command.init))
    }
    content.prompt.onStop = { [unowned self] in stopSession(nil) }
    content.prompt.onDraftChange = { [unowned self] text in
      services.sessionStores.drafts.setText(text, for: conversation.draftKey)

      showPicks(takeShortcode()?.shortcode)
    }
    content.prompt.onAttachmentsChange = { [unowned self] attachments in services.sessionStores.drafts.setAttachments(attachments, for: conversation.draftKey) }
    content.transcript.cards.onDecision = { [unowned self] request, decision in session?.live?.respond(to: request, with: decision) }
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
      let picked = controller.session?.transcriptLevel.flatMap(TranscriptLevel.init)
      let level = picked ?? controller.services.projectStates.state(of: controller.project).transcriptLevel
      controller.content.prompt.bar.picksTranscript = picked != nil

      if controller.content.transcript.level != level { controller.content.transcript.level = level }
    }

    content.historyPage.history.outline.onEscape = { [unowned self] in toggleHistory(nil) }

    if let existing {
      attach(existing)
    } else {
      start()
    }

    let draft = services.sessionStores.drafts[conversation.draftKey]
    content.prompt.draft = draft.text
    content.prompt.attachments = draft.attachments
  }

  /// Links, file rows and page cards in this conversation's transcript, or in the Activity panel while it lists this conversation,
  /// open here.
  func wire(_ transcript: TranscriptView) {
    transcript.onLink = { [unowned self] link in openLink(link) }
    transcript.cards.onOpenPage = { [unowned self] address in showInViewer(.page(address)) }
    transcript.onOpenFile = { [unowned self] path in showInViewer(.file(FilePaths.resolve(path, in: folder))) }
    transcript.fileOfLink = { [unowned self] link in ConversationLinks.file(ofLink: link, in: folder) }
    transcript.fileActions.window = { [unowned self] in window }
    connectSidebar(to: transcript.fileActions)
  }

  func connectSidebar(to actions: FileActions) {
    actions.revealInSidebar = { [unowned self] url in host.revealInSidebar(url) }
    actions.sidebarHolds = { [unowned self] url in host.files?.holds(url) == true }
    actions.pinProject = host.project
    actions.pinTarget = host.sessionCommands
  }

  // MARK: Session

  /// Starts the `claude` process. A failed start is reported once, and the next send tries again.
  func start() {
    loggedIssues = 0
    conversation.start { [self] result, generation in
      switch result {
      case .success(let session):
        // New Conversation from a folder can pick the folder after the launch captured it.
        if session.folderId != folderId {
          do {
            try services.workspace.setFolder(folderId, for: [session])
          } catch {
            showError(error, as: String(localized: .sidebarFolderFailed), on: window)
          }
        }

        if display.isShown { services.workspace.retainHistory(session) } else { releaseHistory(session) }

        observeSession()
      case .failure(let error):
        guard !(error is ProjectTrust.Declined) else { return }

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

  func confirmProjectTrust(_ folder: URL) async throws {
    guard !isClosed else { throw ProjectTrust.Declined() }

    try await ProjectTrust.confirm(folder, in: window)
    guard !isClosed else { throw ProjectTrust.Declined() }
  }

  /// Shows a conversation that already exists. Its history loads read-only, and the first send resumes it,
  /// unless its process is still running, as it is for a conversation whose window was closed.
  private func attach(_ session: Session) {
    conversation.attach(session)
    content.transcript.canFork = session.agent == nil
    restorableSessionId = session.id

    observeSession()
  }

  func setShown(_ isShown: Bool) {
    guard display.isShown != isShown else { return }

    display.isShown = isShown

    // Suggestions for a conversation nobody sees are model requests for nothing.
    if services.workspace.promptSuggestions, let live = session?.live, live.isRunning {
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

      services.workspace.retainHistory(session)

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
      viewer.suspend()

      if let session, !isClosed { services.workspace.deferHistoryRelease(session) }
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
    historyRelease = Task { [workspace = services.workspace] in await workspace.releaseHistory(session) }
  }

  private func observeSession() {
    let generation = conversation.generation

    keepCurrent(self) { controller in
      guard !controller.isClosed, controller.conversation.generation == generation else { return }

      if controller.display.isShown {
        controller.refresh()
      } else if controller.session?.live?.state == .idle {
        controller.viewer.finishDriving()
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

  /// Lists what this conversation did in its window's Activity panel, while the panel shows and this is the conversation on screen.
  func feedActivity() {
    guard host.showsActivity, host.current === self else { return }

    host.activity.list(self)
    // The rows wait for the history, so the reader's place is found among all of them.
    guard session == nil || display.isShown && !display.isLoadingHistory else { return }

    host.activity.show(TranscriptInput(transcript: session?.transcript ?? Transcript(), folder: folder, attachedPaths: services.sessionStores.attachedPaths.byPrompt), projectName: project.lastPathComponent)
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
    viewer.follower.follow(session, isBusy: busy)

    restorableSessionId = session.transcriptFile != nil || !session.transcript.turns.isEmpty ? session.id : nil

    conversation.syncWithTranscript()
    refreshPrompt(session, requests: requests, isBusy: busy)

    let pending = requests.map { PendingRequest(requestId: $0.requestId, toolUseId: $0.toolUseId) }
    let tasks = live?.taskList.tasks ?? TaskList(session.transcript).tasks
    var input = TranscriptInput(transcript: session.transcript, streaming: live?.streamingSnapshot.blocks ?? [], tasks: tasks, pending: pending, isLive: live?.isRunning == true || owner != nil || session.isAgentRunning, sent: sent, folder: folder, attachedPaths: services.sessionStores.attachedPaths.byPrompt)
    input.switchBack = conversation.modelFallback.map { ($0.fallback.itemId, $0.title) }
    let cut = edit ?? rewinding

    // A prompt being edited hides its turn and the ones after it, which run on until the edit is sent.
    if let cut { input = TranscriptInput(transcript: session.transcript.ending(beforeTurn: cut.turn), tasks: tasks, sent: sent, folder: folder, attachedPaths: services.sessionStores.attachedPaths.byPrompt) }

    busySince = busy ? busySince ?? .now : nil

    if let custom = session.customModel {
      let process = session.live.map(ObjectIdentifier.init)

      if localNetwork?.session != session.id || localNetwork?.process != process { localNetwork = (session.id, process, services.modelServers.server(custom.serverId)?.isOnLocalNetwork == true) }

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

  func report(_ error: any Error, as title: String) {
    showError(error, as: title, on: isClosed ? nil : window)
  }

  /// Opens a new conversation holding this one up to the message `messageId`.
  private func fork(at messageId: String) {
    guard let session else { return }

    Task {
      do {
        let forked = try await services.workspace.fork(session, at: messageId, configure: GeneralSettings.configureLaunch, authorize: confirmProjectTrust)

        // The window may have closed during the fork, which leaves `host` unusable.
        guard !isClosed else { return }

        services.windows.showConversation(forked, in: host)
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

      send(ShellRun.prompt(command: command, output: output, status: status))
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
    if !content.transcript.cards.answerOldestRequest(allow: true) { NSSound.beep() }
  }

  @objc func denyRequest(_ sender: Any?) {
    content.transcript.cards.answerOldestRequest(allow: false)
  }

  // MARK: History

  /// Conversation > Show All History and Hide History, and Esc in the history.
  @objc func toggleHistory(_ sender: Any?) {
    showsHistory.toggle()
    window?.makeFirstResponder(showsHistory ? content.historyPage.history.outline : focusView)
    history.watch()
  }

  // MARK: Agents

  /// An Agent call's row opens the subagent it started, which lists under this session.
  private func openAgent(_ toolUseId: String) {
    guard let agent = session?.children.first(where: { $0.agent?.toolUseId == toolUseId }) else {
      log.error("No subagent session for the Agent call \(toolUseId)")
      return NSSound.beep()
    }

    services.windows.showConversation(agent, in: host)
  }

  // MARK: Menus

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
  func markReadIfShown() {
    guard let session, isShown, window?.isMainWindow == true else { return }

    do {
      try services.markRead(session)
    } catch {
      report(error, as: String(localized: .conversationMarkReadFailed))
    }
  }

  /// Opens a link from this conversation's transcript, or from a preview of it.
  func openLink(_ link: Any) -> Bool { links.open(link) }

  // MARK: Viewer

  /// The folder relative addresses and paths resolve in, and a file page may read.
  var folder: URL { conversation.folder }

  /// Shows a page or a file in the conversation's Viewer. The transcript's cards, `show_file`, the file browser and the Servers menu
  /// all come through here. A `preview` file takes the Viewer's preview tab.
  func showInViewer(_ target: ViewerTarget, preview: Bool = false) { viewer.show(target, preview: preview) }

  /// Loads an applet and shows its first Viewer tab, or else its first sidebar list, returning the newest build's errors.
  @discardableResult
  func showApplet(_ folder: URL) async throws -> (loaded: LoadedApplet, errors: [CompilerDiagnostic]) {
    let runtime = services.applets

    // Showing an artifact again after an edit restarts one that crashed.
    if runtime.trust.approval(of: folder) == .crashed { runtime.trust.setEnabled(true, folder, window: host.window) }

    let loaded = runtime.load(folder)

    // The first tab shows the build's progress; an artifact with no tab closes it once it loads.
    if loaded.contents?.tabs.isEmpty != true { viewer.show(runtime.address(of: loaded.folder, mount: ""), title: loaded.name) }

    return try await runtime.withSettled(loaded) { errors in
      guard let contents = loaded.contents else { throw ToolFailure("The applet did not load.") }

      if contents.tabs.isEmpty, let first = contents.lists.first { host.split.showSidebar(.appletList(runtime.address(of: loaded.folder, list: first.id))) }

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

  /// What takes a menu command or a targetless button's action while this conversation is on screen: the conversation, its Viewer,
  /// the commands for the artifact it shows, or its history page.
  func target(forAction action: Selector) -> AnyObject? {
    [self, viewer, viewer.artifactCommands, history].first { $0.responds(to: action) }
  }

  /// The window is closing. A conversation that has run a turn keeps its process; one that never sent a prompt is discarded.
  func close() {
    conversation.close()
    setShown(false)
    if let session { releaseHistory(session) }

    viewer.close()
  }
}
