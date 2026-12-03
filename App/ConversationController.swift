import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Observation

/// One conversation, shown in its project's window beside the sidebar while it is the window's current one.
final class ConversationController: NSObject, NSMenuItemValidation, NSPopoverDelegate, RowRequestActions {
  private let project: URL
  private unowned let app: AppDelegate
  /// The window the conversation belongs to, which can change when it moves to a new window.
  unowned var host: ProjectWindowController
  let content = ConversationView()
  private(set) var session: Session?
  private var starting: Task<Session, any Error>?
  private var startFailed = false
  /// The last send, so prompts reach the CLI in the order they were typed.
  private var sending: Task<Void, Never>?
  private var hasSent = false
  /// Prompts sent and not yet echoed back by the CLI.
  private var sent: [SentPrompt] = []
  private var isClosed = false
  /// Counts the sessions this conversation has started, so only the newest one's observation keeps running.
  private var generation = 0
  /// When the session last went from idle to busy, which the activity timer counts from until the turn has a date.
  private var busySince: Date?
  private let contextPopover = ControlPopover()
  private var agentsPopover: NSPopover?
  /// The click that closed a popover, and that popover's chip. The same click on that chip must not open it again.
  private var closingClick: (chip: NSView, event: Int)?
  /// How many of the session's issues are already in the log.
  private var loggedIssues = 0
  private(set) lazy var viewer = Viewer(conversation: self, store: app.openedPages)
  /// The Viewer waits for an existing conversation's history, whose calls place the pages the user opened.
  private var historyLoading: Task<Void, Never>?
  private var historyRelease: Task<Void, Never>?
  private var streamingRefresh: Task<Void, Never>?
  private var renderedTranscriptRevision: Int?
  @Observable fileprivate final class Display {
    var isShown = false
    var isLoadingHistory = false
  }

  private let display = Display()
  /// Counts the times the history started watching the workspace, so only the newest pass runs.
  private var historyWatch = 0
  /// The session id the window's restorable state holds: a conversation is worth restoring by its id once it has a turn.
  private(set) var restorableSessionId: String?

  var window: NSWindow? { isClosed ? nil : host.window }
  var isShown: Bool { !isClosed && host.current === self }
  /// A conversation that has not sent a prompt, which New Conversation returns to.
  var isBlank: Bool { !hasSent && session?.transcript.turns.isEmpty != false }
  var focusView: NSView { content.prompt.textView }
  private var isBusy: Bool { session?.live.map { $0.state != .idle } == true || isOwnerBusy }
  /// The other process reports busy while background agents run after its turn, so a turn its transcript shows ended counts as idle.
  private var isOwnerBusy: Bool { session?.owner?.isBusy == true && session?.transcript.turns.last?.status == .running }
  private var agentList: AgentListController? { agentsPopover?.contentViewController as? AgentListController }

  var conversationTitle: String { session?.rowTitle ?? String(localized: .conversationNew) }

  /// A blank conversation when `session` is nil, which starts its process at once; otherwise that session's conversation.
  init(app: AppDelegate, host: ProjectWindowController, session existing: Session?) {
    self.app = app
    self.host = host
    project = host.project
    super.init()

    content.prompt.textView.placeholder = String(localized: .conversationPlaceholderNew)
    content.prompt.onSend = { [unowned self] in send() }
    content.prompt.onStop = { [unowned self] in stopSession(nil) }
    content.prompt.onDraftChange = { [unowned self] text in Drafts.set(text, for: draftId) }
    content.prompt.onPrefixChange = { [unowned self] in showPicks() }
    content.transcript.onDecision = { [unowned self] request, decision in session?.live?.respond(to: request, with: decision) }
    content.transcript.onLink = { [unowned self] link in openLink(link) }
    content.transcript.onReply = { [unowned self] text in send(text) }
    content.transcript.onOpenPage = { [unowned self] address in showInViewer(.page(address)) }
    content.transcript.onOpenFile = { [unowned self] path in showInViewer(.file(FilePaths.resolve(path, in: folder))) }
    content.transcript.onFork = { [unowned self] messageId, draft in fork(at: messageId, editing: draft) }
    // Stopping the turn keeps the queued prompts, which the CLI then runs.
    content.transcript.onSendNow = { [unowned self] in stopSession(nil) }
    content.prompt.agents.target = self
    content.prompt.agents.action = #selector(showAgents(_:))
    content.prompt.meter.onClick = { [unowned self] in showContext() }

    content.prompt.menus.menuItems = { [unowned self] kind in
      if kind == .model { return favoriteSection() + menuItems(.model) + [.separator(), pickItem(String(localized: .menuSessionFastMode), #selector(toggleFastMode(_:)), nil), .separator(), saveFavoriteItem(), editFavoritesItem()] }

      return menuItems(kind)
    }

    content.historyPage.history.onOpen = { [unowned self] picked in
      content.showsHistory = false
      app.showConversation(picked, in: self.host)
    }
    content.historyPage.history.outline.onEscape = { [unowned self] in toggleHistory(nil) }

    if let existing {
      attach(existing)
    } else {
      start()
    }

    content.prompt.draft = Drafts.text(for: draftId)
  }

  /// A conversation keeps its draft under its session's id once it has sent a prompt; before that, under its project's.
  private var draftId: String {
    guard !isBlank || !sent.isEmpty, let id = session?.id else { return "new " + project.path }

    return id
  }

  // MARK: Session

  /// Starts the `claude` process. A failed start is reported once, and the next send tries again.
  private func start() {
    if let session { discard(session) }

    session = nil
    SessionPanels.clearUnsaved()
    loggedIssues = 0
    generation += 1
    let starting = Task { [workspace = app.workspace, project] in try await workspace.start(in: project, settings: .lastChosen) { $0.enableTaskTools = true } }
    self.starting = starting
    startFailed = false

    Task { [generation] in
      do {
        let session = try await starting.value
        guard !isClosed, self.generation == generation else { return }

        self.session = session
        SessionPanels.adopt(session: session.id)
        if display.isShown { app.workspace.retainHistory(session) } else { releaseHistory(session) }

        observeSession()
      } catch {
        startFailed = true
        report(error, as: String(localized: .conversationStartFailed))
      }
    }
  }

  /// Shows a conversation that already exists. Its history loads read-only, and the first send resumes it,
  /// unless its process is still running, as it is for a conversation whose window was closed.
  private func attach(_ session: Session) {
    self.session = session
    hasSent = true
    starting = Task { session }
    restorableSessionId = session.id
    observeSession()
  }

  func setShown(_ isShown: Bool) {
    guard display.isShown != isShown else { return }

    display.isShown = isShown

    if isShown {
      historyRelease?.cancel()
      historyRelease = nil
      guard let session else { return }

      app.workspace.retainHistory(session)

      if hasSent, session.live?.isRunning != true {
        loadHistory(session)
      } else {
        refresh()
      }
    } else {
      historyLoading?.cancel()
      historyLoading = nil
      display.isLoadingHistory = false
      streamingRefresh?.cancel()
      streamingRefresh = nil
      content.transcript.suspend()
      viewer.suspend()

      if let session { releaseHistory(session) }
    }
  }

  private func loadHistory(_ session: Session) {
    display.isLoadingHistory = true
    historyLoading = Task { [weak self, workspace = app.workspace] in
      do {
        try await workspace.loadHistory(session)
      } catch {
        if !Task.isCancelled { self?.report(error, as: String(localized: .conversationLoadFailed)) }
      }

      guard let self, !Task.isCancelled else { return }

      display.isLoadingHistory = false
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
      guard !controller.isClosed, controller.generation == generation, controller.display.isShown else { return }

      _ = controller.session?.live?.streaming
      controller.scheduleStreamingRefresh()
    }
  }

  private func scheduleStreamingRefresh() {
    guard streamingRefresh == nil else { return }

    streamingRefresh = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(33))
      guard !Task.isCancelled, let self else { return }

      streamingRefresh = nil
      guard display.isShown, !display.isLoadingHistory, !isClosed, let session,
            session.transcriptRevision == renderedTranscriptRevision else { return }

      content.transcript.showStreaming(session.live?.streamingSnapshot.blocks ?? [])
    }
  }

  /// Pushes the session's state into the window. Runs again whenever something it read changes.
  /// A conversation opened from its history has no process until its first send.
  func refresh() {
    guard !isClosed, display.isShown, !display.isLoadingHistory, let session else { return }

    let live = session.live
    let owner = session.owner
    let requests = live?.pendingPermissions ?? []
    let isWaiting = !requests.isEmpty || live?.state == .requiresAction || owner?.status == "waiting"

    markReadIfShown()

    viewer.follow(session, isBusy: isBusy)

    if isShown {
      host.servers.show(folder, for: self)
      host.shownModel.show(live?.model)
      host.retitle()
      host.sidebar.current = session
    }

    let restorableId = session.transcriptFile != nil || !session.transcript.turns.isEmpty ? session.id : nil

    if restorableId != restorableSessionId {
      restorableSessionId = restorableId
      if isShown { window?.invalidateRestorableState() }
    }

    if !sent.isEmpty {
      let echoed = Set(session.transcript.messages.compactMap(\.uuid))
      sent.removeAll { echoed.contains($0.uuid) }
    }

    // Stop is only for this app's own process.
    content.prompt.isBusy = isBusy && owner == nil
    content.prompt.isLocked = owner != nil
    content.transcript.canReply = owner == nil

    let isBlank = owner == nil && session.transcript.turns.isEmpty && sent.isEmpty

    if let owner {
      content.prompt.textView.placeholder = String(localized: .conversationPlaceholderRunningElsewhere(app: ownerName(entrypoint: owner.entrypoint)))
    } else {
      let asks = requests.contains { RequestKind($0) == .question }
      content.prompt.textView.placeholder = String(localized: isBlank ? .conversationPlaceholderNew : asks ? .conversationPlaceholderOwnAnswer : .conversationPlaceholderReply)
    }

    content.prompt.menus.isHidden = owner != nil

    if let models = live?.initializeInfo?.models, models != InitializeInfo.Model.lastReported { InitializeInfo.Model.lastReported = models }

    showPicks()
    content.prompt.prefixes = favoritePrefixes()

    if let live {
      let context = ContextMeter(used: live.contextUsage?.totalTokens ?? 0, max: live.contextUsage?.maxTokens ?? 0)
      content.prompt.context = context
      (contextPopover.popover?.contentViewController as? MeterListController)?.rows = context.rows(live.contextUsage?.categories ?? [])
    }

    let pending = requests.map { PendingRequest(requestId: $0.requestId, toolUseId: $0.toolUseId) }
    let tasks = live?.taskList.tasks ?? TaskList(session.transcript).tasks
    var input = TranscriptInput(transcript: session.transcript, streaming: live?.streamingSnapshot.blocks ?? [], tasks: tasks, pending: pending, isLive: live?.isRunning == true || owner != nil, sent: sent)
    busySince = isBusy ? busySince ?? .now : nil

    if let busySince {
      let turn = session.transcript.turns.last.flatMap { $0.status == .running ? $0 : nil }
      let text = requests.first.map(RequestKind.init) == .question ? String(localized: .conversationWaitingForAnswer) : activityLine(summary: live?.activity, isWaiting: isWaiting, transcript: session.transcript)
      input.activity = Activity(text: text, since: turn?.startedAt ?? busySince)
    }

    content.transcript.show(input, requests: requests, projectName: projectTitle(project, scratch: app.workspace.scratchDirectory))
    renderedTranscriptRevision = session.transcriptRevision
    showChips(session, live)
  }

  /// Fills the prompt's agents badge, and the agents popover when it is open.
  private func showChips(_ session: Session, _ live: LiveSession?) {
    let transcript = session.transcript
    var chips = ChipCounts()
    chips.runningAgents = transcript.tasks.count { $0.kind == .agent && $0.status.isActive }
    chips.showsAgents = chips.runningAgents > 0 || agentsPopover != nil

    if isShown { host.showChanges(of: session) }

    agentList?.rows = agentRows(transcript)

    content.prompt.chips = chips
    guard let live else { return }

    for issue in live.issues.dropFirst(loggedIssues) { log.error("\(issue)") }

    loggedIssues = live.issues.count
  }

  /// Sends the draft, waiting for the process if it is still starting and resuming the session if its process has exited.
  /// The CLI queues a prompt sent mid-turn.
  /// A reply typed while Claude waits on a question answers it in the user's own words, rather than queueing behind it.
  private func send() {
    let text = content.prompt.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let attachments = content.prompt.attachments
    let favorite = content.prompt.prefixFavorite
    guard !text.isEmpty || !attachments.isEmpty else { return }

    content.prompt.draft = ""
    content.prompt.attachments = []

    if attachments.isEmpty, let live = session?.live, let question = live.pendingPermissions.first(where: { RequestKind($0) == .question }) {
      let questions = question.questions
      let decision: PermissionDecision = questions.count == 1 ? .answer([questions[0].question: text], to: question) : .deny(message: "The user answered in their own words instead of picking options: \(text)")
      if let favorite { change(String(localized: .favoritesApplyFailed)) { $0.model = favorite.model; $0.effort = favorite.effort } with: { try await $0.apply(favorite) } }

      content.transcript.followBottom()
      return live.respond(to: question, with: decision)
    }

    send(text, attachments: attachments, applying: favorite)
  }

  /// A favorite from the draft's prefix code applies before the text goes out. If it fails, nothing is sent and the draft gets its code back.
  private func send(_ text: String, attachments: [PromptAttachment] = [], applying favorite: Favorite? = nil) {
    let prompt = SentPrompt(uuid: UUID().uuidString.lowercased(), text: text, attachments: attachments)
    sent.append(prompt)
    content.transcript.followBottom()
    refresh()

    // A process that exited before its first prompt left nothing to resume, so it starts over like a failed start.
    if startFailed || (!hasSent && session?.live?.isRunning == false) { start() }

    sending = Task { [previous = sending, starting] in
      await previous?.value

      do {
        // A failed start has already put up its own alert.
        guard let session = try? await starting?.value else { return restore(prompt) }

        let live = try await app.workspace.open(session) { $0.enableTaskTools = true }

        if let favorite {
          do {
            try await live.apply(favorite)
            SessionSettings.lastChosen.model = favorite.model
            SessionSettings.lastChosen.effort = favorite.effort
          } catch {
            restore(prompt, prefix: favorite.code + ": ")
            return report(error, as: String(localized: .favoritesApplyFailed))
          }
        }

        try await live.send(PromptAttachment.blocks(text: text, attachments: attachments, base: folder), uuid: prompt.uuid)
        hasSent = true
      } catch {
        restore(prompt)
        report(error, as: String(localized: .conversationSendFailed))
      }
    }
  }

  /// Puts a prompt that was not sent back in the field, after anything typed since.
  private func restore(_ prompt: SentPrompt, prefix: String = "") {
    let draft = content.prompt.draft
    sent.removeAll { $0 == prompt }
    content.prompt.replaceText(draft.isEmpty ? prefix + prompt.text : prefix + draft + "\n" + prompt.text)
    content.prompt.attachments = prompt.attachments + content.prompt.attachments
    refresh()
  }

  private func discard(_ session: Session) {
    Task {
      do {
        try await app.workspace.close(session)
      } catch {
        log.error("Could not discard a blank session: \(error.localizedDescription)")
      }
    }
  }

  func report(_ error: any Error, as title: String) {
    showError(error, as: title, on: isClosed ? nil : window)
  }

  /// Opens a new conversation holding this one up to the message `messageId`, with `draft` in its prompt field to edit and send.
  private func fork(at messageId: String, editing draft: String?) {
    guard let session else { return }

    Task {
      do {
        let forked = try await app.workspace.fork(session, at: messageId) { $0.enableTaskTools = true }
        if let draft { Drafts.set(draft, for: forked.id) }

        // The window may have closed during the fork, which leaves `host` unusable.
        guard !isClosed else { return }

        app.showConversation(forked, in: host)
      } catch {
        report(error, as: String(localized: .conversationForkFailed))
      }
    }
  }

  // MARK: Commands

  @objc func runInTerminal(_ sender: CodeButtonsView) {
    host.runInTerminal(sender.code, in: folder)
  }

  @objc func stopSession(_ sender: Any?) {
    guard let live = session?.live else { return }

    interrupt(live) { [weak self] error in self?.report(error, as: String(localized: .conversationStopFailed)) }
  }

  /// Session > Allow and Deny answer the oldest permission request, as its card's buttons would.
  @objc func allowRequest(_ sender: Any?) {
    if !content.transcript.answerOldestRequest(allow: true) { NSSound.beep() }
  }

  @objc func denyRequest(_ sender: Any?) {
    content.transcript.answerOldestRequest(allow: false)
  }

  @objc func toggleVerboseTranscript(_ sender: Any?) {
    content.transcript.isVerbose.toggle()
  }

  // MARK: History

  /// Keeps the history current while it shows. A pass that finds it hidden reads nothing, which ends the loop.
  private func watchHistory() {
    historyWatch += 1
    keepCurrent(self) { [generation = historyWatch] controller in
      guard controller.historyWatch == generation, controller.content.showsHistory else { return }

      controller.content.historyPage.history.show(controller.app.workspace.projects.first { $0.path.standardizedFileURL.path == controller.project.path }?.sessions ?? [])
    }
  }

  /// View > Show History, and the history's Hide History.
  @objc func toggleHistory(_ sender: Any?) {
    content.showsHistory.toggle()
    window?.makeFirstResponder(content.showsHistory ? content.historyPage.history.outline : content.prompt.textView)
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

    app.showConversation(picked, in: host)
  }

  // MARK: Agents

  @objc func showAgents(_ sender: Any?) {
    guard agentsPopover == nil, !isClosingClick(on: content.prompt.agents) else { return }

    let list = AgentListController()
    list.onStop = { [unowned self] rows in stop(rows) }
    present(list, under: content.prompt.agents, as: \.agentsPopover)
  }

  /// The context ring's popover: how full the context is and what fills it.
  private func showContext() {
    let ring = content.prompt.meter

    contextPopover.open(MeterListController()) { popover in
      refresh()
      popover.show(relativeTo: ring.bounds, of: ring, preferredEdge: .minY)
    }
  }

  /// A click on a chip whose popover is open closes the popover, as any click outside it does, and the chip's action follows.
  /// A mouse-down and its mouse-up share an event number.
  private func isClosingClick(on chip: NSView) -> Bool {
    guard let closingClick, closingClick.chip === chip, let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown else { return false }

    return event.eventNumber == closingClick.event
  }

  /// Shows `list` in a popover above `chip`.
  private func present(_ list: ListController, under chip: NSView, as slot: ReferenceWritableKeyPath<ConversationController, NSPopover?>) {
    let popover = NSPopover()

    popover.behavior = .transient
    popover.contentViewController = list
    popover.delegate = self
    self[keyPath: slot] = popover
    // Fills the list, and puts the agents badge on screen when no agent is running.
    refresh()
    content.layoutSubtreeIfNeeded()
    popover.show(relativeTo: chip.bounds, of: chip, preferredEdge: .minY)
  }

  func popoverWillClose(_ notification: Notification) {
    closingClick = NSApp.currentEvent.flatMap { $0.type == .leftMouseDown ? (content.prompt.agents, $0.eventNumber) : nil }
  }

  func popoverDidClose(_ notification: Notification) {
    agentsPopover = nil

    // The badge leaves with its popover when no agent is running.
    refresh()
  }

  private func stop(_ rows: [AgentRow]) {
    guard let live = session?.live else { return }

    Task {
      do {
        for taskId in rows.filter({ $0.state == .running }).compactMap(\.taskId) { try await live.engine.stopTask(taskId) }
      } catch {
        report(error, as: String(localized: .conversationAgentStopFailed))
      }
    }
  }

  // MARK: Model, effort and permission mode

  /// No process runs this conversation, so its picks are the settings its next launch passes.
  private var awaitsLaunch: Bool { session?.live?.isRunning != true }
  /// The models to pick from: the running process's, else the list the last one reported.
  var models: [InitializeInfo.Model] { session?.live?.initializeInfo?.models ?? InitializeInfo.Model.lastReported }
  var pickedEffort: String? { awaitsLaunch ? session?.settings.effort : session?.live?.effort }
  var pickedFast: Bool { awaitsLaunch ? session?.settings.fastMode == true : session?.live?.fastMode == true }
  var pickedMode: PermissionMode? { awaitsLaunch ? session?.settings.permissionMode : session?.live?.permissionMode }

  /// The model in force, or the one the next launch asks for.
  var pickedModel: InitializeInfo.Model? {
    guard awaitsLaunch else { return session?.live?.modelInfo }

    return models.first { $0.value == session?.settings.model }
  }

  /// A running process takes picks once it has answered `initialize`. A stopped one takes them until a prompt is on its way, since its launch reads them then.
  var canPick: Bool {
    guard let session, session.owner == nil else { return false }

    return awaitsLaunch ? sent.isEmpty : session.live?.initializeInfo != nil
  }

  /// The pickers' titles. Before launch a menu shows only what the settings saved. A model without effort levels hides the effort menu,
  /// whatever level an earlier model left. A favorite's chip in the draft shows the model and effort its send applies.
  func showPicks() {
    guard let session else { return }

    var model = pickedModel
    var modelId = awaitsLaunch ? session.settings.model : session.live?.model
    var effort = pickedEffort

    if let favorite = content.prompt.prefixFavorite {
      model = models.first { $0.value == favorite.model }
      modelId = favorite.model
      effort = favorite.effort
    }

    let modelTitle = modelId == nil ? "" : modelName(model, id: modelId, among: models)
    let effortTitle = model?.supportedEffortLevels?.isEmpty == false ? effort.map(effortName) ?? "" : ""
    let modeTitle = pickedMode.map(modeName) ?? (awaitsLaunch ? "" : String(localized: .conversationUnknownMode))

    content.prompt.menus.show(model: modelTitle, effort: effortTitle, mode: modeTitle, isFast: pickedFast)
  }

  /// The items of a session menu, for the conversation's pickers and the menu bar's. `validateMenuItem` checks the current one.
  func menuItems(_ kind: SessionMenu) -> [NSMenuItem] {
    guard session != nil else { return [] }

    let items: [NSMenuItem]

    switch kind {
    case .model:
      items = models.map { model in
        let item = pickItem(model.displayName, #selector(pickModel(_:)), model.value)
        item.toolTip = model.description
        return item
      }
    case .effort:
      items = (pickedModel?.supportedEffortLevels ?? []).map { pickItem(effortName($0), #selector(pickEffort(_:)), $0) }
    case .mode:
      // The CLI refuses to enter bypassPermissions in a session launched without it, so it is not offered.
      let modes: [PermissionMode] = pickedModel?.supportsAutoMode == true ? [.default, .acceptEdits, .plan, .auto] : [.default, .acceptEdits, .plan]

      items = modes.map { pickItem(modeName($0), #selector(pickPermissionMode(_:)), $0.rawValue) }
    case .favorites:
      items = favoriteMenuItems()
    }

    return items
  }

  /// An item that picks `value` in this conversation, whichever window is key when it is chosen.
  func pickItem(_ title: String, _ action: Selector, _ value: String?) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = self
    item.representedObject = value
    return item
  }

  @objc func pickModel(_ sender: NSMenuItem) {
    guard let value = sender.representedObject as? String else { return }

    change(String(localized: .conversationModelFailed)) { $0.model = value } with: { try await $0.setModel(value) }
  }

  @objc func pickEffort(_ sender: NSMenuItem) {
    guard let level = sender.representedObject as? String else { return }

    change(String(localized: .conversationEffortFailed)) { $0.effort = level } with: { try await $0.setEffort(level) }
  }

  @objc func pickPermissionMode(_ sender: NSMenuItem) {
    guard let mode = (sender.representedObject as? String).map(PermissionMode.init(rawValue:)) else { return }

    // A mode picked for a new conversation is what the next one starts in; one picked partway through, say Plan for one question, is not.
    change(String(localized: .conversationModeFailed), remembers: isBlank) { $0.permissionMode = mode } with: { try await $0.setPermissionMode(mode) }
  }

  @objc func toggleFastMode(_ sender: Any?) {
    let isOn = !pickedFast
    change(String(localized: .conversationFastModeFailed)) { $0.fastMode = isOn } with: { try await $0.setFastMode(isOn) }
  }

  /// Sends a pick to the session. One that succeeds is what the next new conversation starts with;
  /// one that fails is reported, and the row keeps showing what the session still has.
  /// Applies a pick to the running process, or saves it for the next launch when none runs. Either way `edit` also becomes what a new conversation starts with, unless `remembers` is false.
  func change(_ failure: String, remembers: Bool = true, _ edit: @escaping (inout SessionSettings) -> Void, with apply: @escaping (LiveSession) async throws -> Void) {
    guard let session else { return }

    guard !awaitsLaunch, let live = session.live else {
      do {
        try app.workspace.changeSettings(of: session, edit)
        if remembers { edit(&SessionSettings.lastChosen) }
      } catch {
        report(error, as: failure)
      }
      return
    }

    Task {
      do {
        try await apply(live)
        if remembers { edit(&SessionSettings.lastChosen) }
      } catch {
        report(error, as: failure)
      }
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let pick = menuItem.representedObject as? String
    let canPick = canPick

    if let valid = validateFavorite(menuItem, canPick: canPick) { return valid }

    switch menuItem.action {
    case #selector(showAgents(_:)):
      return session?.transcript.tasks.contains { $0.kind == .agent } ?? false
    case #selector(pickModel(_:)):
      menuItem.state = pick == pickedModel?.value ? .on : .off
      return canPick
    case #selector(pickEffort(_:)):
      menuItem.state = pick == pickedEffort ? .on : .off
      return canPick
    case #selector(pickPermissionMode(_:)):
      menuItem.state = pick == pickedMode?.rawValue ? .on : .off
      return canPick
    case #selector(toggleFastMode(_:)):
      // A model without fast mode can still turn off the flag an earlier model set.
      menuItem.state = pickedFast ? .on : .off
      return canPick && (pickedFast || pickedModel?.supportsFastMode == true)
    case #selector(stopSession(_:)):
      return isBusy
    case #selector(allowRequest(_:)), #selector(denyRequest(_:)):
      let isQuestion = content.transcript.oldestRequestKind == .question
      let isAllow = menuItem.action == #selector(allowRequest(_:))
      menuItem.title = String(localized: isQuestion ? (isAllow ? .conversationMenuAnswer : .conversationMenuSkipQuestion) : (isAllow ? .menuSessionAllow : .menuSessionDeny))
      return content.transcript.oldestRequestKind != nil
    case #selector(toggleHistory(_:)):
      menuItem.title = String(localized: content.showsHistory ? .conversationMenuHideHistory : .menuViewShowHistory)
      return true
    case #selector(toggleVerboseTranscript(_:)):
      menuItem.title = String(localized: content.transcript.isVerbose ? .conversationMenuShowNormalTranscript : .menuViewShowVerboseTranscript)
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

  func windowActiveChanged() {
    content.prompt.windowActiveChanged()
    content.transcript.windowActiveChanged()
  }

  /// A web link shows its page in the Viewer and a path link its file; a folder opens in Finder. Command-click opens the link in its
  /// default app instead.
  private func openLink(_ link: Any) -> Bool {
    let isCommand = NSApp.currentEvent?.modifierFlags.contains(.command) == true

    guard let url = FilePaths.target(ofLink: link, in: folder) else {
      guard let web = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }

      if isCommand || !["http", "https"].contains(web.scheme?.lowercased()) {
        NSWorkspace.shared.open(web)
      } else {
        showInViewer(.page(web.absoluteString))
      }

      return true
    }

    var isFolder: ObjCBool = false

    if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) {
      guard let window else { return true }
      let alert = NSAlert()
      alert.messageText = String(localized: .conversationMissingLink(name: url.lastPathComponent))
      alert.informativeText = url.path
      alert.beginSheetModal(for: window)
    } else if isFolder.boolValue || isCommand {
      NSWorkspace.shared.open(url)
    } else {
      showInViewer(.file(url))
    }

    return true
  }

  // MARK: Viewer

  /// The folder relative addresses and paths resolve in, and a file page may read.
  var folder: URL { session?.workingDirectory ?? project }

  /// Shows a page or a file in the conversation's Viewer. The transcript's cards, `show_file`, the file browser and the Servers menu
  /// all come through here.
  func showInViewer(_ target: ViewerTarget) { viewer.show(target) }

  /// Scrolls the transcript to a turn and brings the conversation's window forward, for a Viewer item's Show in Conversation.
  func showTurn(_ turn: Int) {
    content.showsHistory = false
    content.transcript.showTurn(turn)
    window?.makeKeyAndOrderFront(nil)
  }

  /// What takes a menu command or a targetless button's action while this conversation is on screen: the conversation, or its Viewer.
  func target(forAction action: Selector) -> AnyObject? {
    [self, viewer].first { $0.responds(to: action) }
  }

  /// The window is closing. A conversation that has run a turn keeps its process; one that never sent a prompt is discarded.
  func close() {
    setShown(false)
    isClosed = true
    viewer.close(discarding: !hasSent)

    Task {
      await sending?.value
      guard !hasSent, let session = try? await starting?.value else { return }

      discard(session)
    }
  }
}

extension InitializeInfo.Model {
  /// The models the last process reported, so a conversation with none running still offers them.
  @MainActor static var lastReported = UserDefaults.standard.data(forKey: "LastModels").flatMap { try? JSONDecoder().decode([Self].self, from: $0) } ?? [] {
    didSet { UserDefaults.standard.set(try? JSONEncoder().encode(lastReported), forKey: "LastModels") }
  }
}

extension SessionSettings {
  /// What a new conversation starts with: the model, effort, permission mode and fast mode last picked in any conversation.
  static var lastChosen: SessionSettings {
    get { UserDefaults.standard.data(forKey: "LastSessionSettings").flatMap { try? JSONDecoder().decode(SessionSettings.self, from: $0) } ?? SessionSettings() }
    set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "LastSessionSettings") }
  }
}

