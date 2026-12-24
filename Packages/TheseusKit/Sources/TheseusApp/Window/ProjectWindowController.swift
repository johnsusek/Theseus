import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

/// A project window: the session list, one conversation beside it, and that conversation's Viewer at the right.
/// Picking a session in the list swaps the conversation in place; the ones swapped out keep running, with their drafts and Viewers,
/// until the window closes. Back and Forward move through the conversations the window has shown. The quick conversation is a floating window of the
/// Scratch project with only the conversation in it, which hides rather than closes, so it comes back as it was.
public final class ProjectWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
  package var project: URL { projectState.project }
  /// A project window; the quick conversation, floating over every app; or an applet's Claude panel, floating over that applet. The last two
  /// show only the conversation.
  enum Style: Equatable {
    case project, quick
    /// The app's library id.
    case appletPanel(String)
  }

  /// The window's project, servers, bottom panel and conversations, with the app's services, which this window's controllers share.
  private let context: WindowContext
  var services: AppServices { context.services }
  let style: Style
  var isProject: Bool { style == .project }
  var servers: WindowServers { context.servers }
  let split: ProjectSplitController
  var navigator: ConversationNavigator { context.navigator }
  private var projectState: ProjectWindowState { split.state }
  /// The conversation on screen, which can trail `current` while a removal picks the next one.
  private weak var shown: ConversationController?
  private var chromeGeneration = 0
  var conversations: [ConversationController] { navigator.conversations }
  package var current: ConversationController? { navigator.current }
  var sidebar: SessionSidebar? { split.container?.sessions }
  /// The Viewer shows in this window, whichever conversation is on screen. A project window starts as its state says; the quick
  /// conversation and a panel start closed.
  var showsViewer: Bool {
    didSet {
      if isProject, showsViewer != oldValue { services.windows.saveWindows() }
    }
  }
  /// Viewer > Wrap Lines, for the source of every file the window shows. New windows copy it.
  var wrapsLines: Bool {
    didSet {
      current?.viewer.viewController.fileView.wrapsLines = wrapsLines
      services.windows.saveWindows()
    }
  }
  /// The Activity list is on screen above the conversation.
  var showsActivity: Bool { split.slot.viewerSplit.activitySplit.isShown }
  var activity: ActivityPanel { split.slot.viewerSplit.activitySplit.activity }
  var files: FileSidebar? { split.container?.files }
  /// The sessions the sidebar lists, in order, as its last layout found them; the Quick Conversation window has none.
  let listed = ListedSessions()
  var listedSessions: [Session] { listed.sessions }
  var panel: BottomPanel { context.panel }
  private var isClosed = false
  private var isConfirmingClose = false
  private var chrome: WindowChrome?
  private(set) lazy var searchRun = SearchRun(context: context)
  private(set) lazy var sessionCommands = SessionCommands(context: context, split: split, listed: listed)
  private(set) lazy var triggerApproval = TriggerApproval(context: context, split: split)
  private let planPopover = ControlPopover()
  private let projectPopover = PullDownPopover(width: 320, heightKey: "ProjectPickerHeight")
  private let sessionPopover = PullDownPopover(width: 360, heightKey: "SessionPickerHeight")
  /// The model the conversation on screen runs, which decides the model-scoped plan limits the toolbar shows.
  private let shownModel = ShownModel()
  private var sidebarTicker: Timer?
  var projectName: String { project.lastPathComponent }
  package var planMeter: PlanMeter { PlanMeter(services.accountUsage.planUsage, plan: services.accountUsage.planName, balance: services.accountUsage.creditBalance, model: shownModel.id) }

  /// The window the menu bar acts on: the main window's, as NSDocumentController picks it, so a popover's or sheet's key window passes
  /// to the window under it. An inactive app has no main window, and accessibility clients still open its menus, so the frontmost
  /// project window answers.
  static var front: ProjectWindowController? { NSApp.mainWindow?.windowController as? ProjectWindowController ?? frontProject }
  /// The same, passing over the quick conversation, for commands that act on a project the user opened.
  static var frontProject: ProjectWindowController? {
    ([NSApp.mainWindow].compactMap(\.self) + NSApp.orderedWindows).lazy.compactMap { $0.windowController as? ProjectWindowController }.first { $0.isProject }
  }

  /// A project window opens as `state` says, while the quick conversation and a panel have none.
  init(services: AppServices, project: URL, style: Style = .project, state saved: WindowState? = nil) {
    self.style = style
    let isProject = style == .project
    showsViewer = saved?.showsViewer == true
    wrapsLines = saved?.wrapsLines ?? true
    let servers = WindowServers(runner: services.previewServers)
    let state = ProjectWindowState(project: project, projectStates: services.projectStates, sidebar: saved?.sidebar ?? SidebarChoices(), servers: servers, discovery: isProject ? services.files(in: project) : nil, triggers: services.triggers, bookmarks: services.bookmarkStore, runtime: services.applets)
    split = ProjectSplitController(state: state, servers: servers, workspace: services.workspace, showsSidebar: saved?.showsSidebar ?? true)
    let window: NSWindow

    switch style {
    case .project:
      window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 520), styleMask: ProjectWindowController.styleMask, backing: .buffered, defer: false)
    case .quick:
      window = QuickWindow()
    case .appletPanel:
      window = AppletPanel()
    }

    context = WindowContext(project: state.project, services: services, servers: servers, panel: split.slot.panel, navigator: ConversationNavigator(window: window, slot: split.slot))
    super.init(window: window)
    context.controller = self
    navigator.onPresent = { [unowned self] in present($0) }
    navigator.onEmpty = { [unowned self] in newConversation(nil) }

    window.isReleasedWhenClosed = false
    // The app saves and reopens its project windows itself, so they come back whatever the system's setting for closing windows on quit.
    window.isRestorable = false
    window.collectionBehavior.formUnion([.fullScreenNone, .managed, .participatesInCycle])
    // A content view controller sizes the window to its view, so the view starts at the window's size.
    split.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
    window.contentViewController = split
    window.contentMinSize.width = split.minimumWidth

    // A divider drag that collapses the list closes it for the conversation too.
    split.slot.viewerSplit.activitySplit.onShownChange = { [weak self] shown in
      guard let self else { return }

      current?.showsActivity = shown
      guard shown else { return activity.suspend() }

      if let current { feedActivity(from: current) }
    }
    split.slot.viewerSplit.activitySplit.setShown(isProject && saved?.showsActivity == true)
    split.onSidebarShownChange = { [services] in services.windows.saveWindows() }

    window.delegate = self
    servers.window = window
    split.slot.onPanelFocusLost = { [weak self] in self?.window?.makeFirstResponder(self?.current?.focusView) }
    let jumpBar = split.slot.viewerSplit.jumpBar
    // The quick conversation and a panel have no toolbar for the bars to sit under, so they show neither.
    jumpBar.isHidden = saved?.showsJumpBar != true
    jumpBar.fill = { [unowned self] index in index == 0 ? projectMenu() : sessionMenu() }
    let historyBar = split.slot.viewerSplit.historyBar
    historyBar.isHidden = saved?.showsHistoryBar != true
    historyBar.onPick = { [unowned self] session in services.windows.showConversation(session, in: self) }
    historyBar.menuItems = { [unowned self] session in sessionCommands.conversationMenuItems([session]) }

    if let container = state.container {
      wireLists(container)
      chrome = WindowChrome(window: window, split: split, context: context, host: self)
      container.setShown(split.isSidebarShown)
    }

    // Esc in the prompt or the transcript, not in a card, a find bar or the Viewer, and not while the prompt is composing text.
    let hidesOnEscape = { [unowned self] in
      guard let current, let responder = self.window?.firstResponder else { return false }

      let views: [NSTextView] = [current.content.prompt.textView, current.content.transcript.textView]

      return views.contains { $0 === responder && !$0.hasMarkedText() }
    }

    (window as? QuickWindow)?.hidesOnEscape = hidesOnEscape
    (window as? AppletPanel)?.hidesOnEscape = hidesOnEscape

    if isProject {
      keepCurrent(self) { $0.refreshSidebar() }
      sidebarTicker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.refreshAges() }
      }

      // Its rows are not saved, so a panel that was open comes back with a terminal.
      if saved?.showsBottomPanel == true { panel.toggle(in: project) }

      // The bottom panel opens and closes from commands, terminals and server logs, and the lists and their commands set the sidebar
      // choices, so each change of either saves the window.
      keepCurrent(self) { controller in
        _ = (controller.panel.isShown, controller.projectState.sidebar)
        controller.services.windows.saveWindows()
      }
    }
    retitle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectWindowController is built in code") }

  private func wireLists(_ container: SidebarContainer) {
    container.onVisibleKindChange = { [weak self] kind in self?.projectState.sidebarKind = kind }
    let sidebar = container.sessions
    sidebar.onOpen = { [unowned self] picked in services.windows.showConversation(picked, in: self) }
    sidebar.onBlur = { [services] in SidebarSettings.shared.readInView.formIntersection(services.windows.conversations.filter(\.isShown).compactMap { $0.session?.id }) }
    sidebar.commandTarget = self
    sidebar.onRename = { [unowned self] in sessionCommands.commitRename($0, to: $1) }
    sidebar.onRenameFolder = { [unowned self] in sessionCommands.commitFolderRename($0, to: $1) }
    sidebar.onFile = { [unowned self] in sessionCommands.fileSessions($0, in: $1) }
    sidebar.onNest = { [unowned self] in sessionCommands.nestSessions($0, under: $1) }
    container.triggers.linkTarget = sessionCommands
    container.triggers.onTrigger = { [unowned self] item in current?.showInViewer(.file(URL(filePath: item.path))) }
    container.triggers.onRun = { [unowned self] run in
      guard let session = run.session.flatMap(services.workspace.session) else { return NSSound.beep() }

      services.windows.showConversation(session, in: self)
    }
    container.triggers.commandTarget = triggerApproval
    container.search.run = searchRun
    container.files.onSelect = { [unowned self] url in current?.showInViewer(.file(url), preview: true) }
    container.files.onOpen = { [unowned self] url in current?.showInViewer(.file(url)) }
    container.files.actions.pinProject = project
    container.files.actions.pinTarget = sessionCommands
    container.memories.onSelect = { [unowned self] url in current?.showInViewer(.file(url)) }
    container.skills.onSelect = { [unowned self] url in current?.showInViewer(.file(url)) }
    keepCurrent(self) { controller in controller.split.container?.skills.follow(controller.workspaceProject?.sessions.compactMap(\.live) ?? []) }
    container.memories.live = { [unowned self] in current?.session?.live ?? workspaceProject?.sessions.compactMap(\.live).first }
    container.artifacts.onSelect = { [unowned self] artifact in showArtifact(artifact.folder) }
    // Observation re-runs can call these after the window closes, so they hold the controller weakly.
    container.artifacts.library = { [weak self] in self?.services.applets.libraryApplets ?? [] }
    container.appletLists.window = self
    container.appletLists.onGone = { [weak container] address in container?.listGone(address) }
    container.listEntries = { [weak self] in
      guard let self else { return [] }

      return services.applets.sidebarLists(in: self)
    }
    container.memories.session = { [unowned self] id in services.workspace.session(id) }
    container.memories.onOpenSession = { [unowned self] session in services.windows.showConversation(session, in: self) }
  }

  /// Puts the window on screen in `saved`, the frame its state holds, or at its default size when that is empty or on no screen. A
  /// window whose place another window holds, as a copy of the front window's does, or one with no frame while another window shows,
  /// steps down and right from the front window, back to the screen's top left when that would leave the screen. The quick
  /// conversation keeps its own frame.
  func open(at saved: CGRect = .zero) {
    guard let window else { return }

    if style == .quick {
      let name = "Quick Conversation"

      if !window.setFrameUsingName(name), let visible = NSScreen.main?.visibleFrame {
        window.setFrameOrigin(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.minY + (visible.height - window.frame.height) * 2 / 3))
      }

      window.setFrameAutosaveName(name)
      return window.makeKeyAndOrderFront(nil)
    }

    let frame = onScreen(saved, screens: NSScreen.screens.map(\.visibleFrame))
    let restored = !frame.isEmpty

    if restored { window.setFrame(frame, display: false) }

    // The frontmost project window, whether or not the app is active: a folder opened from Finder arrives while it is not.
    let front = NSApp.orderedWindows.first { $0 !== window && $0.windowController is ProjectWindowController && $0.isVisible }
    let covers = NSApp.windows.contains { $0 !== window && $0.windowController is ProjectWindowController && $0.isVisible && $0.frame.origin == window.frame.origin }
    let visible = (front?.screen ?? window.screen ?? NSScreen.main)?.visibleFrame
    var placed = window.frame

    // These set the frame outright: `center()` and `setFrameTopLeftPoint` leave a window this early where it is.
    if let front, !restored || covers {
      placed.origin = NSPoint(x: front.frame.minX + 24, y: front.frame.maxY - 24 - placed.height)

      if let visible, placed.maxX > visible.maxX || placed.minY < visible.minY { placed.origin = NSPoint(x: visible.minX + 24, y: visible.maxY - 24 - placed.height) }

      window.setFrame(placed, display: false)
    } else if !restored, let visible {
      placed.origin = NSPoint(x: visible.midX - placed.width / 2, y: visible.minY + (visible.height - placed.height) * 2 / 3)
      window.setFrame(placed, display: false)
    }

    window.makeKeyAndOrderFront(nil)
  }

  /// Puts an applet's panel on screen, at its saved frame, or the first time beside `appletWindow`, the applet's key window, or in the middle of
  /// the screen when the applet shows none. The panel takes the keyboard while the applet stays the active app.
  func openPanel(beside appletWindow: NSRect) {
    guard let window, case .appletPanel(let id) = style else { return }

    let name = "Applet Panel \(id)"

    if !window.isVisible, !window.setFrameUsingName(name), let visible = (NSScreen.screens.first { $0.frame.intersects(appletWindow) } ?? NSScreen.main)?.visibleFrame {
      var frame = window.frame

      if appletWindow.isEmpty {
        frame.origin = NSPoint(x: visible.midX - frame.width / 2, y: visible.minY + (visible.height - frame.height) * 2 / 3)
      } else {
        let right = appletWindow.maxX + 12
        frame.origin.x = right + frame.width <= visible.maxX ? right : max(visible.minX, appletWindow.minX - 12 - frame.width)
        frame.origin.y = max(visible.minY, appletWindow.maxY - frame.height)
      }

      window.setFrame(frame, display: false)
    }

    window.setFrameAutosaveName(name)
    window.orderFrontRegardless()
    window.makeKey()
  }

  /// Puts `conversation` on screen. Focus stays in the sidebar when a pick there made the swap.
  private func present(_ conversation: ConversationController) {
    let previous = shown
    let responder = window?.firstResponder as? NSView
    let keepsFocus = split.container.map { responder?.isDescendant(of: $0.view) == true } ?? false

    conversation.host = self
    conversation.viewer.viewController.fileView.wrapsLines = wrapsLines
    shown = conversation

    guard conversation !== previous else { return }

    // A transcript still loading has nothing to picture, so the picture from its last time on screen stays.
    if let previous, !previous.content.transcript.isLoading { previous.content.takePicture() }

    previous?.setShown(false)

    // While the list has focus, a session read there keeps its rank, so arrowing on does not reorder the rows underfoot.
    if !keepsFocus, let id = previous?.session?.id { SidebarSettings.shared.readInView.remove(id) }

    split.slot.show(conversation.content)
    observeChrome(for: conversation)
    let wasActivityShown = showsActivity

    // Opening the Activity list feeds it; a list already up gets the new conversation here. It empties at once, and fills when the
    // conversation's history is in.
    if isProject {
      // A conversation new to the window takes the window's choice.
      let shows = conversation.showsActivity ?? showsActivity
      conversation.showsActivity = shows
      split.slot.viewerSplit.activitySplit.setShown(shows)
    }

    if wasActivityShown, showsActivity { feedActivity(from: conversation) }

    conversation.setShown(true)
    previous?.viewer.place()
    conversation.viewer.place()
    services.windows.saveWindows()
    conversation.markReadIfShown()

    if !keepsFocus { window?.makeFirstResponder(conversation.focusView) }
  }

  private func observeChrome(for conversation: ConversationController) {
    chromeGeneration += 1

    keepCurrent(self) { [weak conversation, chromeGeneration] controller in
      guard !controller.isClosed, controller.chromeGeneration == chromeGeneration, let conversation else { return }

      controller.servers.show(conversation.folder, for: conversation)
      controller.shownModel.show(conversation.session?.live?.applied.model)
      controller.sidebar?.current = conversation.session
      controller.retitle()
    }
  }

  /// File > New Conversation: the window's blank conversation, made when it has none, with its prompt in focus. From a folder's context
  /// menu it is filed in that folder. The Viewer stays open or closed as it was.
  @objc func newConversation(_ sender: Any?) {
    let conversation = conversations.first(where: \.isBlank) ?? ConversationController(host: self, session: nil)
    let folderId = ((sender as? NSMenuItem)?.representedObject as? SessionFolder)?.id
    conversation.folderId = folderId

    if let session = conversation.session, session.folderId != folderId {
      do {
        try services.workspace.setFolder(folderId, for: [session])
      } catch {
        showError(error, as: String(localized: .Shared.sidebarFolderFailed), on: window)
      }
    }

    navigator.show(conversation)
    window?.makeFirstResponder(conversation.focusView)
  }

  /// The prompt's plan usage popover. Opening it reads the limits again.
  @objc package func showPlanUsage(_ sender: Any?) {
    guard let gauge = sender as? NSView else { return }

    let list = MeterListController()
    list.action = MeterListAction(title: String(localized: .planUsageSeeAll), symbol: "arrow.right") { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!) }
    planPopover.open(list) { popover in
      keepCurrent(list) { [weak self] list in
        guard let meter = self?.planMeter else { return }

        list.header = meter.header
        list.rows = meter.rows(burn: meter.creditsBurn())
        list.note = GeneralSettings.shared.promptSuggestions && meter.isNearLimit ? String(localized: .planUsageSuggestionsPaused) : nil
      }

      popover.show(relativeTo: gauge.bounds, of: gauge, preferredEdge: gauge.isFlipped ? .maxY : .minY)
      Task { await current?.session?.live?.readPlanUsage() }
    }
  }

  /// Project > Switch Project… and the toolbar breadcrumb's project: the projects pull-down.
  @objc func switchProject(_ sender: Any?) {
    guard let window else { return }

    sessionPopover.close()
    projectPopover.toggle(from: crumb(sender, \.project), in: window) { [unowned self] in
      ProjectPicker(current: project, entries: { [services] query in
        projectEntries(services.workspace.projects, open: services.windows.openProjects, query: query, exists: listsProjectFolder)
      }, onPick: { [services] path in
        _ = services.windows.showProject(at: path)
      }, onNew: { [unowned self] in
        projectPopover.close()
        services.windows.openProject()
      })
    }
  }

  /// Conversation > Switch Conversation… and the toolbar breadcrumb's conversation: the conversations pull-down, which starts with
  /// an empty filter field.
  @objc func switchSession(_ sender: Any?) {
    guard let window else { return }

    projectPopover.close()
    sessionPopover.toggle(from: crumb(sender, \.session), in: window) { [unowned self] in
      projectState.pickerCommands.query = ""
      let list = SessionSidebar(bookmarks: services.bookmarkStore, commands: projectState.pickerCommands)
      list.current = current?.session
      list.commandTarget = self
      list.onOpen = { [unowned self] session in services.windows.showConversation(session, in: self) }
      let picker = SessionPicker(list: list) { [unowned self] in
        sessionPopover.close()
        newConversation(nil)
      }
      keepCurrent(picker) { [weak self] picker in self?.refresh(picker) }
      return picker
    }
  }

  /// The breadcrumb segment a pull-down hangs from: the one pressed, or the first in this window's toolbar; nil while none shows.
  private func crumb(_ sender: Any?, _ half: KeyPath<TitleBreadcrumb, BreadcrumbSegment>) -> BreadcrumbSegment? {
    if let segment = sender as? BreadcrumbSegment { return segment }

    guard window?.toolbar?.isVisible == true else { return nil }

    return chrome?.crumbs.map { $0[keyPath: half] }.first { $0.window === window }
  }

  /// Lays the conversations pull-down's rows out with its own sort, grouping, filter and text.
  private func refresh(_ picker: SessionPicker) {
    let commands = projectState.pickerCommands
    let style = projectState.shownPickerStyle
    picker.show(sidebarLayout(conversationRoots, folders: folders, drafts: draftSessions, style: style, query: commands.query, filter: commands.filter, now: .now), style: style, query: commands.query)
  }

  /// The jump bar's project menu: every project under Today, Yesterday, Previous 7 Days and Older by last activity, then Open Folder; `shown` is this project's.
  private func projectMenu() -> (items: [NSMenuItem], shown: NSMenuItem?) {
    let entries = projectEntries(services.workspace.projects, open: services.windows.openProjects, query: "", exists: listsProjectFolder)
    var items: [NSMenuItem] = []

    // The app delegate takes these through the responder chain.
    for (title, group) in dateSections(entries, date: \.lastActive, byHour: false) {
      items.append(.sectionHeader(title: title))
      items += projectItems([group], action: #selector(AppActions.showProject(_:)), target: nil)
    }

    if !items.isEmpty { items.append(.separator()) }

    let open = NSMenuItem(title: String(localized: .projectOpen), action: #selector(AppActions.openProject(_:)), keyEquivalent: "")
    return (items + [open], items.first { ($0.representedObject as? URL)?.path == project.path })
  }

  /// The jump bar's conversation menu: the sessions as the sidebar sorts and groups them, each with its status mark, then New Conversation;
  /// `shown` is the one on screen.
  private func sessionMenu() -> (items: [NSMenuItem], shown: NSMenuItem?) {
    let layout = sidebarLayout(conversationRoots.filter { !$0.isArchived }, folders: folders, drafts: draftSessions, style: projectState.sessionStyle, query: "", now: .now)
    var items: [NSMenuItem] = []

    for section in layout.sections where !section.sessions.isEmpty && !section.sessions.allSatisfy(\.isArchived) {
      if let title = section.title { items.append(.sectionHeader(title: title)) }

      for session in section.sessions {
        var mark = SessionMark(session)?.mark
        if mark?.size == Mark.dotSize { mark?.size = 5 }

        items.append(.session(session, mark: mark, slotted: false, action: #selector(showPickedSession(_:)), target: self))
      }
    }

    if !items.isEmpty { items.append(.separator()) }

    let new = NSMenuItem(title: String(localized: .Shared.conversationNew), action: #selector(newConversation(_:)), keyEquivalent: "")
    new.target = self
    return (items + [new], items.first { $0.representedObject as? Session === current?.session })
  }

  @objc private func showPickedSession(_ sender: NSMenuItem) {
    guard let session = sender.representedObject as? Session else { return }

    services.windows.showConversation(session, in: self)
  }

  /// File > New Window: another window of this project.
  @objc func newWindow(_ sender: Any?) {
    services.windows.openWindow(for: project)
  }

  /// A new terminal row in the bottom panel, running `code` when it is given some. Its shell takes the keyboard.
  func runInTerminal(_ code: String?, in directory: URL, onFinish: ((_ output: String, _ status: Int32?) -> Void)? = nil) {
    panel.newTerminal(in: directory, code: code, onFinish: onFinish)
    split.slot.focusPanel()
  }

  /// View > Show Bottom Panel. A panel with no rows opens a terminal, and a selected terminal takes the keyboard.
  @objc func toggleBottomPanel(_ sender: Any?) {
    panel.toggle(in: current?.folder ?? project)
    split.slot.focusPanel()
  }

  /// File > Add Folder to Project and the Files sidebar's context menu, which the Files sidebar lists above the project's files.
  @objc func addFolderToProject(_ sender: Any?) {
    guard let files, let window else { return }

    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.directoryURL = project.deletingLastPathComponent()
    panel.beginSheetModal(for: window) { [weak files, panel] response in
      guard response == .OK else { return }

      files?.addFolders(panel.urls)
    }
  }

  @objc func newTerminal(_ sender: Any?) {
    runInTerminal(nil, in: current?.folder ?? project)
  }

  /// Closes the selected row when it is a terminal.
  @objc func closeTerminal(_ sender: Any?) {
    if let id = panel.rows.selectedId { panel.closeTerminal(id) }
  }

  func closeTerminals() { panel.closeTerminals() }

  /// View > Show Activity.
  @objc func toggleActivity(_ sender: Any?) {
    setShowsActivity(!showsActivity)
  }

  /// Opens or closes the Activity list above the conversation on screen. The quick conversation and a panel have none.
  func setShowsActivity(_ shown: Bool) {
    guard isProject, let current else { return }

    current.showsActivity = shown
    split.slot.viewerSplit.activitySplit.setShown(shown)
    services.windows.saveWindows()
  }

  /// The panes show_pane and close_pane name. The Viewer is the conversation's own; the others belong to the window.
  enum Pane: String, CaseIterable {
    case viewer, activity, bottomPanel = "bottom_panel", files, changedFiles = "changed_files", sidebar
  }

  func isShown(_ pane: Pane, for conversation: ConversationController) -> Bool {
    switch pane {
    case .viewer: conversation.viewer.isVisible
    case .activity: showsActivity
    case .bottomPanel: panel.isShown
    case .files: split.shows(.files)
    case .changedFiles: split.shows(.files) && split.state.projectState.changedFilesOnly
    case .sidebar: split.isSidebarShown
    }
  }

  /// Opens or closes `pane` without taking the keyboard. Closing the files or the changed files closes the sidebar.
  func setPane(_ pane: Pane, shown: Bool, for conversation: ConversationController) {
    guard isShown(pane, for: conversation) != shown else { return }

    switch pane {
    case .viewer: shown ? conversation.viewer.show() : conversation.viewer.hide()
    case .activity: setShowsActivity(shown)
    case .bottomPanel: panel.toggle(in: current?.folder ?? project)
    case .files: shown ? split.showSidebar(.files) : split.toggleSidebar(nil)
    case .changedFiles: shown ? split.showUncommitted(nil) : split.toggleSidebar(nil)
    case .sidebar: split.toggleSidebar(nil)
    }
  }

  /// Brings the right panel in line with the conversation on screen: its Viewer while that is shown attached, or nothing.
  func placeViewer() { split.slot.viewerSplit.showViewer(current?.viewer) }

  var isViewerExpanded: Bool { split.slot.viewerSplit.isViewerExpanded }

  func expandViewer() { split.slot.viewerSplit.expandViewer() }

  /// The jump bar, the toolbar's breadcrumbs and its Title item name the project and the conversation on screen; the hidden window
  /// title names the project for the Window menu, and its subtitle the conversation.
  private func retitle() {
    let conversation = current?.conversationTitle ?? String(localized: .Shared.conversationNew)
    let icon = folderIcon(project)

    for crumb in chrome?.crumbs ?? [] { crumb.show(project: projectName, icon: icon, session: conversation) }

    chrome?.title.show(title: projectName, subtitle: conversation)
    split.slot.viewerSplit.jumpBar.show(project: projectName, icon: icon, session: conversation)

    // The session on screen moves to the front; deleted sessions drop out.
    let session = current?.session
    var recent = projectState.recent.filter { $0 !== session && services.workspace.session($0.id) === $0 }
    if let session { recent.insert(session, at: 0) }
    projectState.recent = Array(recent.prefix(30))
    // Archived ones stay in the list, so unarchiving brings them back, but the bar leaves them out unless on screen.
    split.slot.viewerSplit.historyBar.show(projectState.recent.filter { $0 === session || !$0.isArchived }, current: session)

    if window?.title != projectName { window?.title = projectName }

    if window?.subtitle != conversation { window?.subtitle = conversation }
  }

  /// Relative ages in visible lists and the Viewer's start page move with the clock, while some of the window is on screen.
  private func refreshAges() {
    guard window?.occlusionState.contains(.visible) == true else { return }

    refreshSidebar()
    current?.viewer.refreshHome()

    if let picker = sessionPopover.list as? SessionPicker { refresh(picker) }

    if let container = split.container, projectState.sidebarKind == .triggers { container.triggers.refreshCells() }
  }

  func refreshSidebar() {
    guard !isClosed, let container = split.container else { return }

    let style = projectState.sessionStyle
    let query = projectState.commands.query
    let layout = sidebarLayout(conversationRoots, folders: folders, drafts: draftSessions, style: style, query: query, filter: projectState.commands.filter, now: .now)
    listed.sessions = layout.orderedSessions

    switch projectState.sidebarKind {
    case .sessions: container.sessions.show(layout, style: style, query: query)
    case .memories: container.memories.refreshCells()
    default: break
    }
  }

  private var conversationRoots: [Session] {
    let triggers = services.triggers.items(in: services.files(in: project))
    let runSessions = Set(triggers.filter { $0.file?.listRuns != true }.flatMap { $0.runs.compactMap(\.session) })
    let roots = workspaceProject?.rootSessions ?? []
    return roots.filter { !runSessions.contains($0.id) }
  }

  /// The workspace's record of this window's project, nil until the project has a session or a folder.
  var workspaceProject: Project? { context.workspaceProject }

  private var folders: [SessionFolder] { workspaceProject?.folders ?? [] }

  /// This window's conversations that have not sent a prompt, which the sidebar lists as New Conversation.
  private var draftSessions: [Session] { conversations.filter(\.isBlank).compactMap(\.session) }

  /// Shows the Files sidebar with `url` selected, opening the folders that hold it.
  func revealInSidebar(_ url: URL) {
    split.showSidebar(.files)
    files?.reveal(url)
  }

  /// Focuses the toolbar's search field, or the Search list's when Customize Toolbar took the field out.
  @objc func searchAllProjects(_ sender: Any?) {
    if chrome?.focusSearch() == true { return }

    split.showSidebar(.search)
    split.container?.search.focusField()
  }

  /// View > an applet's sidebar list, which the View menu lists after Skills.
  @objc func showAppletList(_ sender: NSMenuItem) {
    guard let address = sender.representedObject as? MountAddress,
          split.container?.visibleAppletLists.contains(where: { $0.address == address }) == true else { return }

    split.showSidebar(.appletList(address))
  }

  var showsSearchList: Bool { split.shows(.search) }

  /// Command-Return in the search field: the Search list with the typed text.
  func showSearchList() { split.showSidebar(.search) }

  /// Shows the Triggers list with the trigger at `path` selected, and its file in the Viewer, as a click on it does.
  func revealTrigger(_ path: String) {
    split.showSidebar(.triggers)
    split.container?.triggers.select(path)
    current?.showInViewer(.file(URL(filePath: path)))
  }

  /// Lists the artifacts and shows the one in `folder` in the Viewer.
  func revealArtifact(_ folder: URL) {
    split.showSidebar(.artifacts)
    split.container?.artifacts.select(folder.path)
    showArtifact(folder)
  }

  /// Registers the artifact so its address resolves, then shows its page, or an applet's first tab or list.
  func showArtifact(_ folder: URL) {
    // A Dock applet runs only in its own process, so it opens there.
    if AppletBundle.isDocked(folder) {
      Task {
        do {
          try await services.appletProcesses.open(folder)
        } catch {
          presentError(error)
        }
      }
      return
    }

    guard let current else { return }

    do {
      let artifact = try services.localArtifacts.open(folder, applet: LocalArtifact.isApplet(folder))
      guard artifact.isApplet else { return current.showInViewer(.page(artifact.url.absoluteString)) }

      let runtime = services.applets

      // An artifact whose manifest Theseus did not write builds nothing until its first tab's approval page is answered.
      guard runtime.trust.approval(of: artifact.folder) != .unapproved else { return current.viewer.show(runtime.address(of: artifact.folder, mount: ""), title: artifact.manifest.name) }

      Task {
        do {
          try await current.showApplet(artifact.folder)
        } catch {
          log.error("Showing \(folder.path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
      }
    } catch {
      presentError(error)
    }
  }

  /// Menu commands and buttons with no target reach the conversation on screen, whichever view has focus, then the sidebar's list
  /// commands, Back and Forward, the session commands and the trigger commands.
  override public func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    if let current, let target = current.target(forAction: action) { return target }

    if projectState.commands.responds(to: action) { return projectState.commands }

    if navigator.responds(to: action) { return navigator }

    if sessionCommands.responds(to: action) { return sessionCommands }

    if triggerApproval.responds(to: action) { return triggerApproval }

    return super.supplementalTarget(forAction: action, sender: sender)
  }

  public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(toggleBottomPanel(_:)): menuItem.title = String(localized: panel.isShown ? .menuViewHideBottomPanel : .menuViewShowBottomPanel)
    case #selector(closeTerminal(_:)): return panel.isShown && panel.selectedTerminal != nil
    case #selector(addFolderToProject(_:)): return files != nil
    case #selector(toggleActivity(_:)):
      menuItem.title = String(localized: showsActivity ? .menuViewHideActivity : .menuViewShowActivity)
      return isProject
    case #selector(toggleJumpBar(_:)):
      menuItem.title = String(localized: split.slot.viewerSplit.jumpBar.isHidden ? .menuViewShowJumpBar : .menuViewHideJumpBar)
      return isProject
    case #selector(toggleHistoryBar(_:)):
      menuItem.title = String(localized: split.slot.viewerSplit.historyBar.isHidden ? .menuViewShowHistoryBar : .menuViewHideHistoryBar)
      return isProject
    case #selector(showAppletList(_:)): menuItem.state = (menuItem.representedObject as? MountAddress).map { split.shows(.appletList($0)) } == true ? .on : .off
    default: break
    }

    return true
  }

  // MARK: Window

  public func windowDidBecomeMain(_ notification: Notification) {
    services.windows.saveWindows()

    if isProject {
      services.applets.windowBecameMain(self)
      split.container?.restoreAppletList()
    }

    current?.markReadIfShown()

    if showsActivity { activity.rebuild() }
  }

  /// The content runs under the toolbar, which draws the scroll edge effect over whatever scrolls beneath it.
  private static let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

  /// What a relaunch, or the project opened again, needs to open the window as it is now.
  var state: WindowState {
    let bars = split.slot.viewerSplit
    var state = WindowState(project: project.path, session: current?.restorableSessionId, frame: window?.frame ?? .zero)
    state.showsSidebar = split.isSidebarShown
    state.showsViewer = showsViewer
    state.showsActivity = showsActivity
    state.showsJumpBar = !bars.jumpBar.isHidden
    state.showsHistoryBar = !bars.historyBar.isHidden
    state.showsBottomPanel = panel.isShown
    state.wrapsLines = wrapsLines
    state.sidebar = projectState.sidebar
    return state
  }

  /// View > Show Jump Bar, above the conversation. New windows copy it.
  @objc func toggleJumpBar(_ sender: Any?) {
    split.slot.viewerSplit.jumpBar.animator().isHidden.toggle()
    services.windows.saveWindows()
  }

  /// View > Show History Bar, under the jump bar. New windows copy it.
  @objc func toggleHistoryBar(_ sender: Any?) {
    split.slot.viewerSplit.historyBar.animator().isHidden.toggle()
    services.windows.saveWindows()
  }

  public func windowDidChangeOcclusionState(_ notification: Notification) {
    if isProject { refreshAges() }
  }

  public func windowDidMove(_ notification: Notification) { services.windows.saveWindows() }

  public func windowDidResize(_ notification: Notification) { services.windows.saveWindows() }

  public func windowShouldClose(_ sender: NSWindow) -> Bool {
    // The quick conversation and a panel hide, so they come back as they were left.
    switch style {
    case .project:
      break
    case .quick:
      sender.orderOut(nil)
      return false
    case .appletPanel(let id):
      services.appletPanels.hide(id)
      return false
    }

    guard !isConfirmingClose else { return false }
    guard conversations.contains(where: { $0.viewer.drafts.hasUnsaved }) else { return true }

    isConfirmingClose = true
    Task {
      defer { isConfirmingClose = false }

      for conversation in conversations {
        guard await conversation.viewer.drafts.confirmClosing(in: sender) else { return }
      }

      sender.close()
    }
    return false
  }

  /// Every conversation closes with the window. One that has run a turn keeps its process; one that never sent a prompt is discarded.
  public func windowWillClose(_ notification: Notification) {
    guard !isClosed else { return }

    // Read before the conversations and terminals close and take their panes with them.
    let closing = state
    isClosed = true
    sidebarTicker?.invalidate()
    sidebarTicker = nil
    split.container?.setShown(false)
    split.container?.appletLists.keep([])
    closeTerminals()

    for conversation in conversations { conversation.close() }

    services.windows.closed(self, state: closing)
    services.applets.closeWindow(self)
    servers.close()
    navigator.close()
  }
}

/// The model of the conversation on screen, observable so the toolbar follows a switch of conversation as well as a change of model.
@MainActor @Observable
final class ShownModel {
  private(set) var id: String?

  func show(_ id: String?) {
    if id != self.id { self.id = id }
  }
}
