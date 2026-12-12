import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Observation
import TheseusCore

/// One conversation, shown in its project's window beside the sidebar while it is the window's current one.
final class ConversationController: NSObject, NSMenuItemValidation, RowRequestActions {
  let project: URL
  unowned let app: AppDelegate
  /// The window the conversation belongs to, which can change when it moves to a new window.
  unowned var host: ProjectWindowController
  let content = ConversationView()
  var session: Session? { display.session }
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
  /// How many of the session's issues are already in the log.
  private var loggedIssues = 0
  private let contextPopover = ControlPopover()
  private(set) lazy var viewer = Viewer(conversation: self, store: app.viewerStore)
  /// Picks made in this window and not yet taken or refused by the session, which the prompt's row shows ahead of the session's own,
  /// so a control never snaps back in between.
  private(set) var held: SessionSettings?
  /// What the last shortcode picked, added to the placeholder until the draft gets text.
  var shortcodeEcho: String?
  /// Picks sent to the session and not yet answered.
  private var applying = 0
  /// The Viewer waits for an existing conversation's history, whose calls place the pages the user opened.
  private var historyLoading: Task<Void, Never>?
  /// The turn a search result asked for, shown once the history is on screen.
  private var foundTurn: (turn: Int, query: String?)?
  private var historyRelease: Task<Void, Never>?
  private var streamingRefresh: Task<Void, Never>?
  private var renderedTranscriptRevision: Int?
  @Observable fileprivate final class Display {
    var session: Session?
    var isShown = false
    var isLoadingHistory = false
  }

  private let display = Display()
  /// Counts the times the history started watching the workspace, so only the newest pass runs.
  private var historyWatch = 0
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
  private var isBusy: Bool { session?.live.map { $0.state != .idle } == true || isOwnerBusy || session?.isAgentRunning == true }
  /// The other process reports busy while background agents run after its turn, so a turn its transcript shows ended counts as idle.
  private var isOwnerBusy: Bool { session?.owner?.isBusy == true && session?.transcript.turns.last?.status == .running }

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
    content.prompt.onDraftChange = { [unowned self] text in
      Drafts.set(text, for: draftId)

      if shortcodeEcho != nil, !text.isEmpty {
        shortcodeEcho = nil
        refresh()
      }

      takeShortcode()
      showPicks()
    }
    content.transcript.onDecision = { [unowned self] request, decision in session?.live?.respond(to: request, with: decision) }
    content.transcript.onLink = { [unowned self] link in openLink(link) }
    content.transcript.onReply = { [unowned self] text in send(text) }
    content.transcript.onOpenPage = { [unowned self] address in showInViewer(.page(address)) }
    content.transcript.onOpenFile = { [unowned self] path in showInViewer(.file(FilePaths.resolve(path, in: folder))) }
    content.transcript.fileOfLink = { [unowned self] link in
      if let url = link as? URL, [sessionLinkScheme, toggleScheme].contains(url.scheme) { return nil }

      guard let target = FilePaths.target(ofLink: link, in: folder) else { return nil }

      return FileManager.default.fileExists(atPath: target.path) ? target : FilePaths.inSubfolder(target, of: folder) ?? target
    }
    content.transcript.fileActions.window = { [unowned self] in window }
    content.transcript.fileActions.revealInSidebar = { [unowned self] url in host.revealInSidebar(url) }
    content.transcript.fileActions.sidebarHolds = { [unowned self] url in host.files?.holds(url) == true }
    content.transcript.onOpenAgent = { [unowned self] toolUseId in openAgent(toolUseId) }
    content.transcript.onFork = { [unowned self] messageId, draft in fork(at: messageId, editing: draft) }
    // Stopping the turn keeps the queued prompts, which the CLI then runs.
    content.transcript.onSendNow = { [unowned self] in stopSession(nil) }
    content.transcript.onEditQueued = { [unowned self] in editQueued() }
    content.prompt.bar.meter.target = self
    content.prompt.bar.meter.action = #selector(showContext(_:))
    content.prompt.bar.usage.action = #selector(ProjectWindowController.showPlanUsage(_:))
    keepCurrent(self) { controller in controller.content.prompt.bar.plan = controller.host.planMeter }

    wirePicks()
    keepCurrent(self) { controller in
      let level = ProjectViewSettings.of(controller.project).transcriptLevel

      if controller.content.transcript.level != level { controller.content.transcript.level = level }
    }

    content.historyPage.history.onOpen = { [unowned self] picked in
      content.showsHistory = false
      app.showConversation(picked)
    }
    content.historyPage.history.projectName = { [unowned app] in projectTitle(of: $0, scratch: app.workspace.scratchDirectory) }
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

    display.session = nil
    SessionPanels.clearUnsaved()
    loggedIssues = 0
    generation += 1
    let starting = Task { [workspace = app.workspace, project] in
      try await ensureTrusted()
      return try await workspace.start(in: project, settings: .lastChosen, configure: configureLaunch)
    }
    self.starting = starting
    startFailed = false

    Task { [generation] in
      do {
        let session = try await starting.value
        guard !isClosed, self.generation == generation else { return }

        display.session = session
        SessionPanels.adopt(session: session.id)

        if display.isShown { app.workspace.retainHistory(session) } else { releaseHistory(session) }

        observeSession()
      } catch {
        startFailed = true
        guard !(error is ProjectTrust.Declined) else { return }

        report(error, as: String(localized: .conversationStartFailed))
      }
    }
  }

  /// Theseus makes its scratch folders itself, so only project folders ask.
  private func ensureTrusted() async throws {
    guard project.standardizedFileURL != app.workspace.scratchDirectory else { return }

    try await ProjectTrust.ensure(project, in: window)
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
      content.transcript.isLoading = false
      streamingRefresh?.cancel()
      streamingRefresh = nil
      content.transcript.suspend()
      viewer.suspend()

      if let session { releaseHistory(session) }
    }
  }

  /// Until the history is in, the transcript shows a spinner and the prompt reads as a reply with its picks, not as a new conversation.
  private func loadHistory(_ session: Session) {
    display.isLoadingHistory = true
    content.transcript.isLoading = true
    content.prompt.textView.placeholder = String(localized: .conversationPlaceholderReply)
    showPicks()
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
      try? await Task.sleep(for: .milliseconds(33))
      guard !Task.isCancelled, let self else { return }

      streamingRefresh = nil
      guard display.isShown, !display.isLoadingHistory, !isClosed, let session,
            session.transcriptRevision == renderedTranscriptRevision else { return }

      content.transcript.showStreaming(session.live?.streamingSnapshot.blocks ?? [])
    }
  }

  /// Updates the transcript and prompt after a change to the visible session.
  func refresh() {
    guard !isClosed, display.isShown, !display.isLoadingHistory, let session else { return }

    let live = session.live
    let owner = session.owner
    let requests = live?.pendingPermissions ?? []
    let busy = isBusy
    let isWaiting = !requests.isEmpty || live?.state == .requiresAction || owner?.status == "waiting"

    markReadIfShown()
    viewer.follow(session, isBusy: busy)

    restorableSessionId = session.transcriptFile != nil || !session.transcript.turns.isEmpty ? session.id : nil

    if !sent.isEmpty {
      let echoed = Set(session.transcript.messages.compactMap(\.uuid))
      sent.removeAll { echoed.contains($0.uuid) }
    }

    refreshPrompt(session, requests: requests, isBusy: busy)

    let pending = requests.map { PendingRequest(requestId: $0.requestId, toolUseId: $0.toolUseId) }
    let tasks = live?.taskList.tasks ?? TaskList(session.transcript).tasks
    var input = TranscriptInput(transcript: session.transcript, streaming: live?.streamingSnapshot.blocks ?? [], tasks: tasks, pending: pending, isLive: live?.isRunning == true || owner != nil || session.isAgentRunning, sent: sent, folder: folder, attachedPaths: app.attachedPaths.all)
    busySince = busy ? busySince ?? .now : nil

    if let busySince {
      let turn = session.transcript.turns.last.flatMap { $0.status == .running ? $0 : nil }
      let text = requests.first.map(RequestKind.init) == .question ? String(localized: .conversationWaitingForAnswer) : activityLine(summary: live?.activity, isWaiting: isWaiting, isStreaming: live?.streamingSnapshot.blocks.isEmpty == false, transcript: session.transcript)
      input.activity = Activity(text: text, since: turn?.startedAt ?? busySince)
    }

    content.transcript.show(input, requests: requests, projectName: projectTitle(project, scratch: app.workspace.scratchDirectory))
    renderedTranscriptRevision = session.transcriptRevision
    showFoundTurn()

    guard let live else { return }

    for issue in live.issues.dropFirst(loggedIssues) { log.error("\(issue)") }

    loggedIssues = live.issues.count
  }

  private func refreshPrompt(_ session: Session, requests: [PermissionRequest], isBusy: Bool) {
    let live = session.live
    let owner = session.owner

    // Stop is only for this app's own process. A subagent's prompt only shows what it runs with.
    content.prompt.isBusy = isBusy && owner == nil && session.agent == nil
    content.prompt.isLocked = owner != nil || session.agent != nil
    content.transcript.canReply = owner == nil

    let isBlank = owner == nil && session.transcript.turns.isEmpty && sent.isEmpty

    if let agent = session.agent {
      content.prompt.textView.placeholder = String(localized: .conversationPlaceholderAgent(type: agent.type ?? "general-purpose"))
    } else if owner != nil {
      content.prompt.textView.placeholder = String(localized: .conversationPlaceholderRunningElsewhere)
    } else {
      let asks = requests.contains { RequestKind($0) == .question }
      let placeholder = String(localized: isBlank ? .conversationPlaceholderNew : asks ? .conversationPlaceholderOwnAnswer : .conversationPlaceholderReply)
      content.prompt.textView.placeholder = shortcodeEcho.map { String(localized: .shortcodeApplied(placeholder: placeholder, pick: $0)) } ?? placeholder
    }

    content.prompt.textView.suggestion = owner == nil && !isBusy && requests.isEmpty && sent.isEmpty ? live?.promptSuggestion : nil

    if let models = live?.initializeInfo?.models, models != InitializeInfo.Model.lastReported { InitializeInfo.Model.lastReported = models }

    showPicks()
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

  /// Sends the draft, waiting for the process if it is still starting and resuming the session if its process has exited.
  /// The CLI queues a prompt sent mid-turn.
  /// A reply typed while Claude waits on a question answers it in the user's own words, rather than queueing behind it.
  private func send() {
    let draft = content.prompt.draft
    let attachments = content.prompt.attachments
    let match = Shortcode.prefix(of: draft, among: Shortcode.all(for: models))
    let code = match?.shortcode.keeping(pickedEffort, among: models)
    let text = String(draft.dropFirst(match?.length ?? 0)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || !attachments.isEmpty else { return }

    content.prompt.draft = ""
    content.prompt.attachments = []

    if attachments.isEmpty, let live = session?.live, let question = live.pendingPermissions.first(where: { RequestKind($0) == .question }) {
      let questions = question.questions
      let decision: PermissionDecision = questions.count == 1 ? .answer([questions[0].question: text], to: question) : .deny(message: ownWordsPrefix + text)
      if let code { pick(code.favorite, failure: String(localized: .shortcodeApplyFailed)) }

      content.transcript.followBottom()
      return live.respond(to: question, with: decision)
    }

    send(text, attachments: attachments, applying: code)
  }

  /// A shortcode from the start of the draft applies before the text goes out. If it fails, nothing is sent and the draft gets its code back.
  private func send(_ text: String, attachments: [PromptAttachment] = [], applying code: Shortcode? = nil) {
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

        if session.live?.isRunning != true { try await ensureTrusted() }

        let live = try await app.workspace.open(session, configure: configureLaunch)

        if let code {
          do {
            try await live.apply(code.favorite)
            SessionSettings.lastChosen.model = code.model
            SessionSettings.lastChosen.effort = code.effort
          } catch {
            restore(prompt, prefix: code.code + ": ")
            return report(error, as: String(localized: .shortcodeApplyFailed))
          }
        }

        // Recorded ahead of the send, so the echo finds its files.
        app.attachedPaths.record(PromptAttachment.paths(of: attachments, base: folder), for: prompt.uuid)
        try await live.send(PromptAttachment.blocks(text: text, attachments: attachments, base: folder), uuid: prompt.uuid)
        hasSent = true
      } catch {
        restore(prompt)
        guard !(error is ProjectTrust.Declined) else { return }

        report(error, as: String(localized: .conversationSendFailed))
      }
    }
  }

  /// Takes the prompts queued behind the running turn back into the draft, once each is out of the CLI's queue. One the turn has
  /// already taken in stays where it is.
  private func editQueued() {
    guard let live = session?.live else { return }

    let queued = sent
    Task { [sending] in
      await sending?.value

      do {
        for prompt in queued where try await live.cancelQueued(prompt.uuid) { restore(prompt) }
      } catch {
        report(error, as: String(localized: .conversationEditQueuedFailed))
      }
    }
  }

  /// Puts a prompt that was not sent back in the field, after anything typed since, and forgets the paths it was to go out with.
  private func restore(_ prompt: SentPrompt, prefix: String = "") {
    let draft = content.prompt.draft
    sent.removeAll { $0 == prompt }
    app.attachedPaths.record([], for: prompt.uuid)
    content.prompt.draft = draft.isEmpty ? prefix + prompt.text : prefix + draft + "\n" + prompt.text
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
        let forked = try await app.workspace.fork(session, at: messageId, configure: configureLaunch)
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

    interrupt(live) { [weak self] error in self?.report(error, as: String(localized: .conversationStopFailed)) }
  }

  /// Conversation > Allow and Deny answer the oldest permission request, as its card's buttons would.
  @objc func allowRequest(_ sender: Any?) {
    if !content.transcript.answerOldestRequest(allow: true) { NSSound.beep() }
  }

  @objc func denyRequest(_ sender: Any?) {
    content.transcript.answerOldestRequest(allow: false)
  }

  // MARK: History

  /// Keeps the history current while it shows. A pass that finds it hidden reads nothing, which ends the loop.
  private func watchHistory() {
    historyWatch += 1
    keepCurrent(self) { [generation = historyWatch] controller in
      guard controller.historyWatch == generation, controller.content.showsHistory else { return }

      // Subagents list only under their session in the sidebar.
      controller.content.historyPage.history.show(controller.app.workspace.projects.flatMap(\.sessions).filter { $0.agent == nil })
    }
  }

  /// History > Show All History, and the history's Hide History.
  @objc func toggleHistory(_ sender: Any?) {
    content.showsHistory.toggle()
    window?.makeFirstResponder(content.showsHistory ? content.historyPage.history.outline : focusView)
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

  /// No process runs this conversation, so its picks are the settings its next launch passes.
  var awaitsLaunch: Bool { session?.live?.isRunning != true }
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
    guard let session, session.owner == nil, session.agent == nil else { return false }

    return awaitsLaunch ? sent.isEmpty : session.live?.initializeInfo != nil
  }

  /// The entry the session's model shows as: for the CLI's `default`, the listed model it resolves to.
  var shownModel: InitializeInfo.Model? { pickedModel.flatMap { models.shown(for: $0) } }

  /// The modes to pick from. The CLI refuses bypassPermissions in a session launched without the flag Settings adds, so it is offered only then.
  var modes: [PermissionMode] {
    var modes: [PermissionMode] = pickedModel?.supportsAutoMode == true ? [.default, .acceptEdits, .plan, .auto] : [.default, .acceptEdits, .plan]

    if GeneralSettings.shared.allowsBypassPermissions { modes.append(.bypassPermissions) }

    return modes
  }

  /// The items of a session menu in the menu bar. `validateMenuItem` checks the current one.
  func menuItems(_ kind: SessionMenu) -> [NSMenuItem] {
    guard session != nil else { return [] }

    func modelItem(_ model: InitializeInfo.Model) -> NSMenuItem {
      let item = pickItem(model.displayName, #selector(pickModel(_:)), model.value)
      item.toolTip = model.description
      return item
    }

    switch kind {
    case .model:
      let older = models.older
      guard !older.isEmpty else { return models.current.map(modelItem) }

      let other = NSMenuItem(title: String(localized: .conversationSettingsOtherModels), action: nil, keyEquivalent: "")
      other.submenu = NSMenu()
      other.submenu?.items = older.map(modelItem)
      return models.current.map(modelItem) + [.separator(), other]
    case .effort:
      return (pickedModel?.supportedEffortLevels ?? []).map { pickItem(effortName($0), #selector(pickEffort(_:)), $0) }
    case .mode:
      return modes.map { pickItem(modeName($0), #selector(pickPermissionMode(_:)), $0.rawValue) }
    case .favorites:
      return favoriteItems() + [.separator()] + favoriteEditItems()
    }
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

    pick(model: value)
  }

  @objc func pickEffort(_ sender: NSMenuItem) {
    guard let level = sender.representedObject as? String else { return }

    pick(effort: level)
  }

  @objc func pickPermissionMode(_ sender: NSMenuItem) {
    guard let mode = (sender.representedObject as? String).map(PermissionMode.init(rawValue:)) else { return }

    pick(mode: mode)
  }

  @objc func toggleFastMode(_ sender: Any?) { setFastMode(!pickedFast) }

  func pick(model value: String) {
    change(String(localized: .conversationModelFailed)) { $0.model = value } with: { try await $0.setModel(value) }
  }

  func pick(effort level: String) {
    change(String(localized: .conversationEffortFailed)) { $0.effort = level } with: { try await $0.setEffort(level) }
  }

  /// A mode picked for a new conversation is what the next one starts in; one picked partway through, say Plan for one question, is not.
  func pick(mode: PermissionMode) {
    change(String(localized: .conversationModeFailed), remembers: isBlank) { $0.permissionMode = mode } with: { try await $0.setPermissionMode(mode) }
  }

  func setFastMode(_ isOn: Bool) {
    change(String(localized: .conversationFastModeFailed)) { $0.fastMode = isOn } with: { try await $0.setFastMode(isOn) }
  }

  /// Applies a pick to the running process, or saves it for the next launch when none runs. One that succeeds is also what a new
  /// conversation starts with, unless `remembers` is false. One that fails is reported, and the row goes back to what the session
  /// still has once no pick is waiting.
  func change(_ failure: String, remembers: Bool = true, _ edit: @escaping (inout SessionSettings) -> Void, with apply: @escaping (LiveSession) async throws -> Void) {
    guard let session else { return }

    var picked = held ?? SessionSettings()
    edit(&picked)
    held = picked
    applying += 1
    showPicks()

    guard !awaitsLaunch, let live = session.live else {
      do {
        try app.workspace.changeSettings(of: session, edit)
        if remembers { edit(&SessionSettings.lastChosen) }
      } catch {
        report(error, as: failure)
      }

      return endApplying()
    }

    Task {
      do {
        try await apply(live)
        if remembers { edit(&SessionSettings.lastChosen) }
      } catch {
        report(error, as: failure)
      }

      endApplying()
    }
  }

  /// The session took or refused a pick. The held picks go once nothing is waiting.
  private func endApplying() {
    applying -= 1
    if applying == 0 { held = nil }

    showPicks()
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let pick = menuItem.representedObject as? String
    let canPick = canPick

    if let valid = validateFavorite(menuItem, canPick: canPick) { return valid }

    switch menuItem.action {
    case #selector(pickModel(_:)):
      menuItem.state = pick == shownModel?.value ? .on : .off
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
    case #selector(focusPrompt(_:)):
      return session?.agent == nil && !content.showsHistory
    case #selector(compactConversation(_:)):
      return canCompact
    case #selector(allowRequest(_:)), #selector(denyRequest(_:)):
      let isQuestion = content.transcript.oldestRequestKind == .question
      let isAllow = menuItem.action == #selector(allowRequest(_:))
      menuItem.title = String(localized: isQuestion ? (isAllow ? .conversationMenuAnswer : .conversationMenuSkipQuestion) : (isAllow ? .menuConversationAllow : .menuConversationDeny))
      return content.transcript.oldestRequestKind != nil
    case #selector(toggleHistory(_:)):
      menuItem.title = String(localized: content.showsHistory ? .conversationMenuHideHistory : .menuHistoryShowAll)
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

    if let url = link as? URL, url.scheme == sessionLinkScheme {
      openMentioned(url.absoluteString.dropFirst(sessionLinkScheme.count + 1).removingPercentEncoding ?? "")
      return true
    }

    guard let target = FilePaths.target(ofLink: link, in: folder) else {
      guard let web = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }

      if isCommand || !["http", "https"].contains(web.scheme?.lowercased()) {
        NSWorkspace.shared.open(web)
      } else {
        showInViewer(.page(web.absoluteString))
      }

      return true
    }

    let url = content.transcript.fileOfLink(link) ?? target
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
      showInViewer(.file(url, line: FilePaths.line(ofLink: link)))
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

  /// Shows a turn a search found, with `query` in the Find bar, once the history is read.
  func showFound(turn: Int, query: String?) {
    foundTurn = (turn, query)
    content.showsHistory = false
    window?.makeKeyAndOrderFront(nil)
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

  /// The picks of a transcript's last reply and last turn, as the CLI records them; any it leaves out come from `fallback`. The model
  /// is the listed entry its id resolves to, so it reads by name.
  init(transcript: Transcript, fallback: SessionSettings, models: [InitializeInfo.Model]) {
    self = fallback
    permissionMode = transcript.turns.last?.permissionMode ?? fallback.permissionMode
    let reply = transcript.messages.last { message in
      guard case .assistant(let reply) = message.kind else { return false }

      return reply.parentToolUseId == nil && reply.message.model != "<synthetic>"
    }
    guard let reply, case .assistant(let body) = reply.kind else { return }

    let id = reply.raw["requestedModel"]?.string ?? body.message.model
    model = (models.first { $0.value == id } ?? models.first { $0.value != "default" && $0.resolvedModel == id })?.value ?? id
    effort = reply.raw["effort"]?.string ?? fallback.effort
    fastMode = reply.raw["message"]?["usage"]?["speed"]?.string.map { $0 == "fast" } ?? fallback.fastMode
  }
}

/// Every launch turns on the task tools, leaves thinking text out as the desktop app does, and offers Bypass when Settings allows it.
/// A conversation saved in Bypass after Settings stopped allowing it starts in Ask instead, since the CLI would refuse the mode.
@MainActor
func configureLaunch(_ options: inout SessionOptions) {
  options.enableTaskTools = true
  options.thinkingDisplay = .omitted

  if GeneralSettings.shared.allowsBypassPermissions { return options.extraArguments.append("--allow-dangerously-skip-permissions") }

  if options.permissionMode == .bypassPermissions { options.permissionMode = .default }
}
