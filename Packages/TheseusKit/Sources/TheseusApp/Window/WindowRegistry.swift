import AppKit
import ClaudeWorkspace
import ConversationKit
import Observation
import TheseusCore
import TheseusStorage

/// The open project windows and the quick conversation's window: finds, opens and lists them and their conversations for code that
/// works across windows, saves the list on every change and opens it again at launch. Made by `AppServices` at first use.
@MainActor @Observable
public final class WindowRegistry {
  /// The services, which own the registry.
  unowned let services: AppServices
  /// The open project windows, observable through `keepCurrent`. Every change saves them and follows the open projects' files.
  private(set) var all: [ProjectWindowController] = [] {
    didSet {
      saveWindows()
      services.watchProjectFiles()
    }
  }
  /// The quick conversation's window, kept for the app's life once made, so it comes back as it was left.
  @ObservationIgnored private(set) var quick: ProjectWindowController?
  /// The app's one Viewer window, made with the registry so it follows the main window from launch.
  @ObservationIgnored private(set) lazy var viewerWindow = ViewerWindow { [unowned self] in all }
  /// The windows of the sidebar's lists, made with the registry for the same reason.
  @ObservationIgnored private(set) lazy var sidebarWindows = SidebarWindows { [unowned self] in all }
  /// The project window that was main last, which the Viewer and sidebar windows follow.
  @ObservationIgnored private weak var followed: ProjectWindowController?
  @ObservationIgnored private var projectPanel: NSOpenPanel?
  /// The New Project sheet, or its own window when no project window or Projects window was there to hold it.
  @ObservationIgnored private var newProjectWindow: NSWindow?
  /// Set while the windows open at the last quit come back, so their half-restored state is not saved over the saved list.
  @ObservationIgnored private var isRestoring = false
  @ObservationIgnored private var isSaveScheduled = false
  /// The windows as last saved, with the closed windows each project opens again from.
  @ObservationIgnored private var saved = AppSettings.shared.read(.windows) ?? SavedWindows()

  init(services: AppServices) {
    self.services = services
    _ = viewerWindow
    _ = sidebarWindows
    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameMain(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
  }

  @objc private func windowBecameMain(_ notification: Notification) {
    guard let host = (notification.object as? NSWindow)?.windowController as? ProjectWindowController, host.isProject else { return }

    follow(host)
  }

  private func follow(_ host: ProjectWindowController?) {
    followed = host
    viewerWindow.follow(host)
    sidebarWindows.follow(host)
  }

  /// View > Detach Sidebar: moves the sidebar's lists into windows of their own, or back into each project window.
  public func setSidebarDetached(_ isDetached: Bool) {
    GeneralSettings.shared.sidebarDetached = isDetached
    sidebarWindows.setEnabled(isDetached)
  }

  /// View > Detach Viewer: moves the Viewer into a window of its own, or back into each project window.
  public func setViewerDetached(_ isDetached: Bool) {
    GeneralSettings.shared.viewerDetached = isDetached
    viewerWindow.setEnabled(isDetached)
  }

  /// A closing window that was main last hands the Viewer and sidebar windows to the front project window left, since AppKit can
  /// make one of them main next, which they ignore.
  func followFront(leaving closing: ProjectWindowController) {
    guard followed === closing else { return }

    follow(NSApp.orderedWindows.lazy.compactMap { $0.windowController as? ProjectWindowController }.first { $0 !== closing && $0.isProject })
  }

  /// The open project windows, front to back.
  private var frontToBack: [ProjectWindowController] { all.sorted { ($0.window?.orderedIndex ?? 0) < ($1.window?.orderedIndex ?? 0) } }

  /// Every conversation open in a project window or the quick conversation.
  var conversations: [ConversationController] { (all + (quick.map { [$0] } ?? [])).flatMap(\.conversations) }
  /// The Viewers of the project windows and the quick conversation's window.
  var viewers: [Viewer] { (all + (quick.map { [$0] } ?? [])).map(\.viewer) }
  /// The projects shown in a window.
  var openProjects: [URL] { all.map(\.project) }

  /// The projects Open Recent lists, most recently opened first.
  public var recentProjects: [ProjectEntry] {
    TheseusCore.recentProjects(services.workspace.projects, open: openProjects, opened: services.projectStates.openedDates, exists: listsProjectFolder)
  }

  func conversation(for session: Session) -> ConversationController? { conversations.first { $0.session === session } }

  /// Closes idle `claude` processes, sooner for conversations no window shows. A conversation counts as shown while its project has a
  /// window, where its sidebar row is, or while a window holds it.
  public func closeIdleProcesses() {
    let projects = Set(openProjects.map(\.standardizedFileURL.path))
    let held = Set(conversations.compactMap(\.session?.id))

    services.workspace.closeIdleProcesses { session in
      held.contains(session.id) || session.project.map { projects.contains($0.path.standardizedFileURL.path) } == true
    }
  }

  /// The frontmost window showing the project.
  func window(for project: URL) -> ProjectWindowController? {
    let path = project.standardizedFileURL.path
    let shown = all.filter { $0.project.path == path }

    return NSApp.orderedWindows.lazy.compactMap { window in shown.first { $0.window === window } }.first ?? shown.first
  }

  /// Saves the open project windows, front to back, for the next launch to open again, with the closed ones. It saves on every change
  /// rather than at quit, so the windows come back after the app is killed or crashes. Changes in one pass save once.
  func saveWindows() {
    guard !isRestoring, !isSaveScheduled else { return }

    isSaveScheduled = true

    Task {
      isSaveScheduled = false
      saved.open = frontToBack.map(\.state)
      AppSettings.shared.write(saved, .windows)
    }
  }

  /// Opens the project windows that were open at quit, in their frames and front to back, once `firstScan` has found their sessions.
  /// A session that no longer exists comes back as a blank conversation. A project folder that is missing, as on a drive not mounted,
  /// does not come back, and its window is kept as the project's closed one for when the folder is opened again.
  /// Returns whether any window comes back.
  public func restoreWindows(after firstScan: Task<Void, Never>) -> Bool {
    let missing = saved.open.filter { entry in
      var isFolder: ObjCBool = false
      return !FileManager.default.fileExists(atPath: entry.project, isDirectory: &isFolder) || !isFolder.boolValue
    }

    for entry in missing.reversed() { saved.close(entry) }

    saved.open.removeAll { missing.contains($0) }
    isRestoring = true
    // The windows count as open before the scan, so opening a folder from Finder meanwhile finds its window instead of making another.
    let restoring = saved.open.reversed().map { entry -> (ProjectWindowController, WindowState) in
      let host = ProjectWindowController(services: services, project: URL(filePath: entry.project, directoryHint: .isDirectory).standardizedFileURL, state: entry)
      all.append(host)
      return (host, entry)
    }

    guard !restoring.isEmpty else {
      isRestoring = false
      saveWindows()
      return false
    }

    Task {
      await firstScan.value

      var placed: [NSPoint] = []

      for (host, entry) in restoring where all.contains(where: { $0 === host }) {
        var session = entry.session.flatMap(services.workspace.session)

        if let restored = session, conversation(for: restored) != nil { session = nil }

        if host.current == nil || session != nil { host.navigator.show(ConversationController(host: host, session: session)) }

        var frame = onScreen(entry.frame, screens: NSScreen.screens.map(\.visibleFrame))

        // A window saved on a display that has gone opens as a new window does.
        if frame.isEmpty {
          host.open()
          continue
        }

        // A window saved on top of another steps down and right, so neither hides the other.
        while placed.contains(frame.origin) { frame.origin = NSPoint(x: frame.minX + 24, y: frame.minY - 24) }

        placed.append(frame.origin)
        host.window?.setFrame(frame, display: false)
        host.window?.makeKeyAndOrderFront(nil)
      }

      // The Viewer and sidebar windows opened with the first window that became main, under the ones restored after it.
      viewerWindow.bringForward()
      sidebarWindows.bringForward()
      isRestoring = false
      saveWindows()
    }

    return true
  }

  /// Opens a blank conversation in `folder`, in the project's front window when it has one.
  public func openConversation(in folder: URL) {
    let project = folder.standardizedFileURL

    if let host = window(for: project) {
      host.newConversation(nil)
      host.window?.makeKeyAndOrderFront(nil)
    } else {
      openWindow(for: project)
    }

    UserDefaults.standard.set(project.path, forKey: "LastProject")
  }

  /// Opens a blank conversation in `folder` with `text` as its draft. Anything already typed in the blank conversation stays, above
  /// the text.
  func draftConversation(in folder: URL, _ text: String) {
    openConversation(in: folder)
    guard let conversation = window(for: folder)?.current, conversation.isBlank else { return }

    let draft = conversation.content.prompt.draft
    conversation.content.prompt.draft = draft.isEmpty ? text : draft + "\n\n" + text
  }

  /// Folders opened from Finder or the Dock answer an open Open panel, so the panel goes. A folder that launched the app waits for
  /// `firstScan`, since its conversation saves records.json and would replace the records the scan has not read yet.
  public func open(_ folders: [URL], after firstScan: Task<Void, Never>) {
    projectPanel?.cancel(nil)

    Task {
      await firstScan.value

      for url in folders { openConversation(in: url) }
    }
  }

  /// What a new window of `project` starts as: where the project's window is or last was, else as the most recent window is or was.
  /// Windows still being restored wait off screen at their default frames, so meanwhile a new window copies their saved states.
  private func newWindowState(_ project: URL) -> WindowState {
    saved.start(for: project.standardizedFileURL.path, front: isRestoring ? saved.open : frontToBack.map(\.state))
  }

  /// A new window of `project`, showing `session`'s conversation or a blank one.
  @discardableResult
  func openWindow(for project: URL, session: Session? = nil) -> ProjectWindowController {
    let state = newWindowState(project)
    let host = ProjectWindowController(services: services, project: project.standardizedFileURL, state: state)
    services.projectStates.state(of: project).openedAt = Date()

    all.append(host)
    host.navigator.show(ConversationController(host: host, session: session))
    host.open(at: state.frame)
    return host
  }

  /// Brings the session's conversation forward where it is open, or shows it in `preferred`, the project's front window, or a new window.
  func showConversation(_ session: Session, in preferred: ProjectWindowController? = nil) {
    if let open = conversation(for: session) {
      open.projectWindow.navigator.show(open)
      bringForward(open.projectWindow)
      return
    }

    let project = ((session.agentRoot ?? session).project?.path ?? session.workingDirectory).standardizedFileURL

    guard let host = preferred?.project == project ? preferred : window(for: project) else {
      openWindow(for: project, session: session)
      return
    }

    host.navigator.show(ConversationController(host: host, session: session))
    bringForward(host)
  }

  /// Brings `host` forward with the keyboard. A pick in the window of one of its lists keeps the keyboard there, and brings
  /// `host` out from behind a window such as Projects or Settings.
  private func bringForward(_ host: ProjectWindowController) {
    guard let window = host.window else { return }
    guard sidebarWindows.keyWindow(for: host) != nil, !window.isMiniaturized else { return window.makeKeyAndOrderFront(nil) }
    guard !window.isMainWindow, NSApp.mainWindow !== viewerWindow.window else { return }

    window.orderFront(nil)
    window.makeMain()
  }

  /// The sidebar's Open in New Window: a conversation open elsewhere moves to the new window, since a session has one conversation.
  func showConversationInNewWindow(_ session: Session) {
    let project = session.project?.path ?? session.workingDirectory

    guard let open = conversation(for: session) else {
      openWindow(for: project, session: session)
      return
    }

    let old = open.projectWindow
    let state = newWindowState(old.project)
    let host = ProjectWindowController(services: services, project: old.project, state: state)

    all.append(host)
    old.navigator.remove(open)
    host.navigator.show(open)
    host.open(at: state.frame)
  }

  /// Brings `preferred` forward when it shows the project, else the project's front window, or opens one.
  @discardableResult
  public func showProject(at url: URL, preferring preferred: ProjectWindowController? = nil) -> ProjectWindowController {
    let project = url.standardizedFileURL
    guard let host = preferred?.project == project ? preferred : window(for: project) else { return openWindow(for: project) }

    host.window?.makeKeyAndOrderFront(nil)
    return host
  }

  /// The floating Scratch window, made with a blank conversation the first time.
  public func showQuickConversation() {
    if let quick {
      quick.window?.makeKeyAndOrderFront(nil)
      quick.window?.makeFirstResponder(quick.current?.focusView)
      return
    }

    let host = ProjectWindowController(services: services, project: services.workspace.scratchDirectory, style: .quick)
    quick = host
    host.navigator.show(ConversationController(host: host, session: nil))
    host.open()
  }

  /// A blank conversation in the last project, or the Open panel.
  public func newConversation() {
    var isFolder: ObjCBool = false

    guard let path = UserDefaults.standard.string(forKey: "LastProject"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return openProject() }

    openConversation(in: URL(filePath: path, directoryHint: .isDirectory))
  }

  /// File > New Project…: a sheet on the main window when it is a project's or the Projects window, else on the front project window,
  /// and a small window when neither is open or another sheet is in the way. One already open comes forward.
  public func newProject() {
    if let newProjectWindow, newProjectWindow.isVisible { return (newProjectWindow.sheetParent ?? newProjectWindow).makeKeyAndOrderFront(nil) }

    let controller = NewProjectController(services: services)
    let main = NSApp.mainWindow.flatMap { $0.windowController is ProjectsWindowController ? $0 : nil }

    if let host = main ?? ProjectWindowController.frontProject?.window, host.isVisible, host.attachedSheet == nil {
      host.makeKeyAndOrderFront(nil)
      host.contentViewController?.presentAsSheet(controller)
      newProjectWindow = controller.view.window
      return
    }

    let window = NSWindow(contentViewController: controller)
    window.styleMask = [.titled, .closable]
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    // Above the floating sidebar lists, as the Open panel is.
    window.level = .modalPanel
    window.center()
    window.makeKeyAndOrderFront(nil)
    newProjectWindow = window
  }

  /// The Open panel, brought forward when it is already open.
  public func openProject() {
    if let projectPanel { return projectPanel.makeKeyAndOrderFront(nil) }

    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    projectPanel = panel

    Task {
      let response = await panel.begin()
      projectPanel = nil
      guard response == .OK, let url = panel.url else { return }

      openConversation(in: url)
    }
  }

  /// A click on the Dock icon brings back a minimized window when none is showing, and opens nothing.
  public func reopen(isAppHidden: Bool) {
    let projectWindows = all.compactMap(\.window)

    // A hidden app's windows are not visible either; unhiding brings them back.
    if isAppHidden || projectPanel != nil || projectWindows.contains(where: \.isVisible) { return }

    projectWindows.first(where: \.isMiniaturized)?.deminiaturize(nil)
  }

  /// A project window closed, and its conversations with it. `state` is the window's as it was before they closed, which the project
  /// opens again from.
  func closed(_ host: ProjectWindowController, state: WindowState) {
    guard all.contains(where: { $0 === host }) else { return }

    saved.close(state)
    all.removeAll { $0 === host }
  }
}
