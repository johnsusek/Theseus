import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Quartz

/// One conversation, shown in its project's window beside the sidebar while it is the window's current one.
final class ConversationController: NSObject, NSMenuItemValidation, NSPopoverDelegate, RowRequestActions {
  private let project: URL
  private unowned let app: AppDelegate
  /// The window the conversation belongs to, which can change when it moves to a new window.
  unowned var host: ProjectWindowController
  let content = ConversationView()
  /// The conversation and its side panes, which the window puts beside its sidebar.
  private(set) lazy var panes = PaneSplitController(content: content)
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
  private var agentsPopover: NSPopover?
  private var changesPopover: NSPopover?
  /// The click that closed a popover, and that popover's chip. The same click on that chip must not open it again.
  private var closingClick: (chip: NSView, event: Int)?
  /// How many of the session's issues are already in the log.
  private var loggedIssues = 0
  private(set) lazy var preview = Preview(conversation: self)
  private(set) lazy var browser = Browser(conversation: self)
  /// How much wider the window got to make room for each side pane, given back when the pane closes.
  private var paneGrowth: [SidePane: Double] = [:]
  private var linkPopover: NSPopover?
  /// Counts the times the history started watching the workspace, so only the newest pass runs.
  private var historyWatch = 0
  /// The session id the window's restorable state holds: a conversation is worth restoring by its id once it has a turn.
  private(set) var restorableSessionId: String?

  var window: NSWindow? { host.window }
  var isShown: Bool { host.current === self }
  /// A conversation that has not sent a prompt, which New Conversation returns to.
  var isBlank: Bool { !hasSent && session?.transcript.turns.isEmpty != false }
  var focusView: NSView { content.prompt.textView }
  private var isBusy: Bool { session?.live.map { $0.state != .idle } == true || isOwnerBusy }
  /// The other process reports busy while background agents run after its turn, so a turn its transcript shows ended counts as idle.
  private var isOwnerBusy: Bool { session?.owner?.isBusy == true && session?.transcript.turns.last?.status == .running }
  private var agentList: AgentListController? { agentsPopover?.contentViewController as? AgentListController }
  private var changeList: ChangeListController? { changesPopover?.contentViewController as? ChangeListController }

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
    content.transcript.onDecision = { [unowned self] request, decision in session?.live?.respond(to: request, with: decision) }
    content.transcript.onLink = { [unowned self] link, rect in openLink(link, at: rect) }
    content.transcript.onReply = { [unowned self] text in send(text) }
    content.transcript.onOpenPage = { [unowned self] address in browser.reveal(address) }
    content.prompt.agents.target = self
    content.prompt.agents.action = #selector(showAgents(_:))
    content.prompt.changes.target = self
    content.prompt.changes.action = #selector(showChanges(_:))
    content.prompt.desktop.target = app
    content.prompt.desktop.action = #selector(AppDelegate.showPrivateDesktop(_:))
    content.prompt.settingsItems = { [unowned self] in settingsMenuItems() }
    content.picks.menuItems = { [unowned self] button in
      if button === content.picks.other { return otherMenuItems() }

      if button === content.picks.model { return menuItems(.model) + [.separator(), pickItem(String(localized: .menuSessionFastMode), #selector(toggleFastMode(_:)), nil), .separator(), saveFavoriteItem()] }

      return menuItems(button === content.picks.effort ? .effort : .mode)
    }
    content.picks.favorites.target = self
    content.picks.favorites.action = #selector(pickFavorite(_:))
    content.picks.favorites.menu = NSMenu()
    content.picks.favorites.menu?.items = [editFavoritesItem()]

    content.historyPage.history.onOpen = { [unowned self] picked in
      content.showsHistory = false
      app.showConversation(picked, in: host)
    }
    content.historyPage.history.outline.onEscape = { [unowned self] in toggleHistory(nil) }

    if let existing {
      attach(existing)
    } else {
      start()
    }
  }

  // MARK: Session

  /// Starts the `claude` process. A failed start is reported once, and the next send tries again.
  private func start() {
    if let session { discard(session) }

    session = nil
    loggedIssues = 0
    generation += 1
    let starting = Task { [workspace = app.workspace, project] in try await workspace.start(in: project, settings: .lastChosen) { $0.enableTaskTools = true } }
    self.starting = starting
    startFailed = false

    Task { [generation] in
      do {
        session = try await starting.value

        // A pass for an earlier start reads nothing observable, which ends its loop.
        keepCurrent(self) { controller in
          if controller.generation == generation { controller.refresh() }
        }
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

    keepCurrent(self) { $0.refresh() }

    Task {
      do {
        try await app.workspace.loadHistory(session)
      } catch {
        report(error, as: String(localized: .conversationLoadFailed))
      }
    }
  }

  /// Pushes the session's state into the window. Runs again whenever something it read changes.
  /// A conversation opened from its history has no process until its first send.
  private func refresh() {
    guard let session else { return }

    let live = session.live
    let owner = session.owner
    let requests = live?.pendingPermissions ?? []
    let isWaiting = !requests.isEmpty || live?.state == .requiresAction || owner?.status == "waiting"

    markReadIfShown()

    if isShown {
      host.controls.show(app.controls.project(browserFolder), for: self)
      host.retitle()
      host.sidebar.current = session
    }

    let restorableId = session.transcript.turns.isEmpty ? nil : session.id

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

    content.picks.isHidden = !isBlank || live == nil
    // Past the first prompt the picks move into the prompt, so the mode a conversation runs in always shows.
    content.prompt.settings.isHidden = isBlank || live?.isRunning != true

    if let live {
      let model = modelName(live.modelInfo, id: live.model, among: live.initializeInfo?.models ?? [])
      let effort = live.effort.map(effortName) ?? ""
      let mode = live.permissionMode.map(modeName) ?? String(localized: .conversationUnknownMode)
      let favorites = favoriteState(live)
      content.picks.show(model: model, effort: effort, mode: mode, segments: favorites.segments, selected: favorites.selected)
      content.picks.favorites.isEnabled = live.initializeInfo != nil
      content.prompt.prefixes = favorites.prefixes
      content.prompt.showSettings(mode: mode, detail: [model, effort.isEmpty ? "" : String(localized: .conversationSettingsEffort(effort: effort)), String(localized: .conversationSettingsMode(mode: mode))].filter { !$0.isEmpty }.joined(separator: " \u{B7} "))
      content.prompt.context = ContextMeter(used: live.contextUsage?.totalTokens ?? 0, max: live.contextUsage?.maxTokens ?? 0)
    }

    let pending = requests.map { PendingRequest(requestId: $0.requestId, toolUseId: $0.toolUseId) }
    let tasks = live?.taskList.tasks ?? TaskList(session.transcript).tasks
    var input = TranscriptInput(transcript: session.transcript, streaming: live?.streaming.blocks ?? [], tasks: tasks, pending: pending, isLive: live?.isRunning == true || owner != nil, sent: sent)
    busySince = isBusy ? busySince ?? .now : nil

    if let busySince {
      let turn = session.transcript.turns.last.flatMap { $0.status == .running ? $0 : nil }
      let text = requests.first.map(RequestKind.init) == .question ? String(localized: .conversationWaitingForAnswer) : activityLine(summary: live?.activity, isWaiting: isWaiting, transcript: session.transcript)
      input.activity = Activity(text: text, since: turn?.startedAt ?? busySince)
    }

    content.transcript.show(input, requests: requests, projectName: projectTitle(project, scratch: app.workspace.scratchDirectory))
    showChips(session, live)
  }

  /// Fills the prompt's agents badge and changes chip and whichever of their popovers is open.
  private func showChips(_ session: Session, _ live: LiveSession?) {
    let transcript = session.transcript
    var chips = ChipCounts()
    chips.runningAgents = transcript.tasks.count { $0.kind == .agent && $0.status.isActive }
    chips.showsAgents = chips.runningAgents > 0 || agentsPopover != nil
    chips.changedFiles = transcript.changedFiles.count
    chips.added = transcript.changedFiles.reduce(0) { $0 + $1.lineDelta.added }
    chips.removed = transcript.changedFiles.reduce(0) { $0 + $1.lineDelta.removed }
    chips.drivesDesktop = app.privateDesktop.holder === session

    agentList?.rows = agentRows(transcript)
    changeList?.rows = changeRows(transcript.changedFiles, base: session.workingDirectory)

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
    let favorite = content.prompt.prefixFavorite
    guard !text.isEmpty else { return }

    content.prompt.draft = ""

    if let live = session?.live, let question = live.pendingPermissions.first(where: { RequestKind($0) == .question }) {
      let questions = question.questions
      let decision: PermissionDecision = questions.count == 1 ? .answer([questions[0].question: text], to: question) : .deny(message: "The user answered in their own words instead of picking options: \(text)")
      if let favorite { change(String(localized: .favoritesApplyFailed)) { $0.model = favorite.model; $0.effort = favorite.effort } with: { try await $0.apply(favorite) } }

      return live.respond(to: question, with: decision)
    }

    send(text, applying: favorite)
  }

  /// A favorite from the draft's prefix code applies before the text goes out. If it fails, nothing is sent and the draft gets its code back.
  private func send(_ text: String, applying favorite: Favorite? = nil) {
    let prompt = SentPrompt(uuid: UUID().uuidString.lowercased(), text: text)
    sent.append(prompt)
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

        try await live.send(text, uuid: prompt.uuid)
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
    content.prompt.draft = draft.isEmpty ? prefix + prompt.text : prefix + draft + "\n" + prompt.text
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

  private func report(_ error: any Error, as title: String) {
    showError(error, as: title, on: isClosed ? nil : window)
  }

  // MARK: Commands

  /// A shell code block's Run button: the code runs in a new Terminal window, in the session's folder.
  @objc func runInTerminal(_ sender: CodeButtonsView) {
    let directory = (session?.workingDirectory ?? project).path
    let script = FileManager.default.temporaryDirectory.appending(path: "Theseus-\(UUID().uuidString.prefix(8)).command")
    let quoted = "'" + directory.replacingOccurrences(of: "'", with: "'\\''") + "'"

    do {
      try "cd \(quoted)\n\(sender.code)\n".write(to: script, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    } catch {
      return report(error, as: String(localized: .conversationTerminalFailed))
    }

    Task {
      do {
        try await NSWorkspace.shared.open([script], withApplicationAt: URL(filePath: "/System/Applications/Utilities/Terminal.app"), configuration: NSWorkspace.OpenConfiguration())
      } catch {
        report(error, as: String(localized: .conversationTerminalFailed))
      }
    }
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
    content.historyPage.history.session(for: sender)?.answerPermission(allow: true)
  }

  func denyRow(_ sender: NSControl) {
    content.historyPage.history.session(for: sender)?.answerPermission(allow: false)
  }

  func answerRow(_ sender: NSPopUpButton) {
    guard let label = sender.selectedItem?.representedObject as? String else { return }

    content.historyPage.history.session(for: sender)?.answerQuestion(label)
  }

  /// A plan or several questions read in full in their own conversation.
  func reviewRow(_ sender: NSControl) {
    guard let picked = content.historyPage.history.session(for: sender) else { return }

    app.showConversation(picked, in: host)
  }

  // MARK: Agents and changes

  @objc func showAgents(_ sender: Any?) {
    guard agentsPopover == nil, !isClosingClick(on: content.prompt.agents) else { return }

    let list = AgentListController()
    list.onStop = { [unowned self] rows in stop(rows) }
    present(list, under: content.prompt.agents, as: \.agentsPopover)
  }

  @objc func showChanges(_ sender: Any?) {
    guard changesPopover == nil, !isClosingClick(on: content.prompt.changes) else { return }

    present(ChangeListController(), under: content.prompt.changes, as: \.changesPopover)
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
    let chip = notification.object as? NSPopover === agentsPopover ? content.prompt.agents : content.prompt.changes

    closingClick = NSApp.currentEvent.flatMap { $0.type == .leftMouseDown ? (chip, $0.eventNumber) : nil }
  }

  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === agentsPopover { agentsPopover = nil } else { changesPopover = nil }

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

  /// The items of a session menu, for a blank conversation's pickers and the menu bar's. `validateMenuItem` checks the current one.
  func menuItems(_ kind: SessionMenu) -> [NSMenuItem] {
    guard let live = session?.live else { return [] }

    let items: [NSMenuItem]

    switch kind {
    case .model:
      items = (live.initializeInfo?.models ?? []).map { model in
        let item = pickItem(model.displayName, #selector(pickModel(_:)), model.value)
        item.toolTip = model.description
        return item
      }
    case .effort:
      items = (live.modelInfo?.supportedEffortLevels ?? []).map { pickItem(effortName($0), #selector(pickEffort(_:)), $0) }
    case .mode:
      // The CLI refuses to enter bypassPermissions in a session launched without it, so it is not offered.
      let modes: [PermissionMode] = live.modelInfo?.supportsAutoMode == true ? [.default, .acceptEdits, .plan, .auto] : [.default, .acceptEdits, .plan]

      items = modes.map { pickItem(modeName($0), #selector(pickPermissionMode(_:)), $0.rawValue) }
    case .favorites:
      items = favoriteMenuItems()
    }

    return items
  }

  /// The prompt's settings menu: the favorites, the permission modes, then the model and effort in submenus.
  private func settingsMenuItems() -> [NSMenuItem] {
    let favorites = favoriteItems()
    let efforts = menuItems(.effort)
    let model = submenu(String(localized: .menuSessionModel), menuItems(.model) + [.separator(), pickItem(String(localized: .menuSessionFastMode), #selector(toggleFastMode(_:)), nil), .separator(), saveFavoriteItem()])
    return favorites + (favorites.isEmpty ? [] : [.separator()]) + menuItems(.mode) + [.separator(), model] + (efforts.isEmpty ? [] : [submenu(String(localized: .menuSessionEffort), efforts)])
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
    let isSetup = !content.picks.isHidden

    change(String(localized: .conversationModeFailed)) { if isSetup { $0.permissionMode = mode } } with: { try await $0.setPermissionMode(mode) }
  }

  @objc func toggleFastMode(_ sender: Any?) {
    guard let isOn = session?.live.map({ !$0.fastMode }) else { return }

    change(String(localized: .conversationFastModeFailed)) { $0.fastMode = isOn } with: { try await $0.setFastMode(isOn) }
  }

  /// Sends a pick to the session. One that succeeds is what the next new conversation starts with;
  /// one that fails is reported, and the row keeps showing what the session still has.
  func change(_ failure: String, remember: @escaping (inout SessionSettings) -> Void, with apply: @escaping (LiveSession) async throws -> Void) {
    guard let live = session?.live else { return }

    Task {
      do {
        try await apply(live)
        remember(&SessionSettings.lastChosen)
      } catch {
        report(error, as: failure)
        // A segment already shows the failed pick as selected.
        refresh()
      }
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let live = session?.live
    let pick = menuItem.representedObject as? String
    // A resumed session has a live process before it has answered `initialize`.
    let canPick = live?.isRunning == true && live?.initializeInfo != nil

    if let valid = validateFavorite(menuItem, canPick: canPick) { return valid }

    switch menuItem.action {
    case #selector(showAgents(_:)):
      return session?.transcript.tasks.contains { $0.kind == .agent } ?? false
    case #selector(showChanges(_:)):
      return !(session?.transcript.changedFiles.isEmpty ?? true)
    case #selector(pickModel(_:)):
      menuItem.state = pick == live?.modelInfo?.value ? .on : .off
      return canPick
    case #selector(pickEffort(_:)):
      menuItem.state = pick == live?.effort ? .on : .off
      return canPick
    case #selector(pickPermissionMode(_:)):
      menuItem.state = pick == live?.permissionMode?.rawValue ? .on : .off
      return canPick
    case #selector(toggleFastMode(_:)):
      // A model without fast mode can still turn off the flag an earlier model set.
      menuItem.state = live?.fastMode == true ? .on : .off
      return canPick && (live?.fastMode == true || live?.modelInfo?.supportsFastMode == true)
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

  /// A path link shows its file in a Quick Look popover pointing at the link, and a folder opens in Finder; web links open as usual.
  private func openLink(_ link: Any, at rect: NSRect) -> Bool {
    guard let url = FilePaths.target(ofLink: link, in: session?.workingDirectory ?? project) else { return false }

    var isFolder: ObjCBool = false

    if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) {
      guard let window else { return true }
      let alert = NSAlert()
      alert.messageText = String(localized: .conversationMissingLink(name: url.lastPathComponent))
      alert.informativeText = url.path
      alert.beginSheetModal(for: window)
    } else if isFolder.boolValue {
      NSWorkspace.shared.open(url)
    } else {
      quickLook(url, at: rect)
    }

    return true
  }

  private func quickLook(_ url: URL, at rect: NSRect) {
    linkPopover?.close()
    let view = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 560, height: 420), style: .normal)!
    view.previewItem = url as NSURL
    let controller = NSViewController()
    controller.view = view
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = controller
    popover.show(relativeTo: rect, of: content.transcript.textView, preferredEdge: .maxY)
    linkPopover = popover
  }

  // MARK: Side panes

  /// The folder a file page may read, and relative addresses resolve in.
  var browserFolder: URL { session?.workingDirectory ?? project }

  /// Opens a side pane. On screen the window grows to its right by the pane's width, as far as its screen allows, so the transcript keeps
  /// its width; a conversation behind another opens the pane without moving the window.
  func showPane(_ controller: NSViewController, in pane: SidePane) {
    guard let window, !panes.isShowing(pane) else { return }

    if isShown, let visible = window.screen?.visibleFrame {
      var frame = window.frame
      let growth = max(0, min(pane.width, visible.width - frame.width))

      paneGrowth[pane] = growth
      frame.size.width += growth
      frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.width))
      window.setFrame(frame, display: true)
    }

    panes.show(controller, in: pane)
  }

  func hidePane(_ pane: SidePane) {
    guard let window, panes.isShowing(pane) else { return }

    panes.hide(pane)

    if isShown, let growth = paneGrowth[pane] { window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: window.frame.width - growth, height: window.frame.height)), display: true) }

    paneGrowth[pane] = nil
  }

  /// What takes a menu command or a targetless button's action while this conversation is on screen: the conversation, or its browser,
  /// preview or the Private Desktop.
  func target(forAction action: Selector) -> AnyObject? {
    [self, browser, preview, app.desktopPane].first { $0.responds(to: action) }
  }

  /// The window is closing. A conversation that has run a turn keeps its process; one that never sent a prompt is discarded.
  func close() {
    isClosed = true
    preview.close()
    browser.close()

    Task {
      await sending?.value
      guard !hasSent, let session = try? await starting?.value else { return }

      discard(session)
    }
  }
}

extension SessionSettings {
  /// What a new conversation starts with: the model, effort, permission mode and fast mode last picked in any conversation.
  static var lastChosen: SessionSettings {
    get { UserDefaults.standard.data(forKey: "LastSessionSettings").flatMap { try? JSONDecoder().decode(SessionSettings.self, from: $0) } ?? SessionSettings() }
    set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "LastSessionSettings") }
  }
}

