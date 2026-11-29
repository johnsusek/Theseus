import AppKit
import ClaudeWorkspace
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let workspace: Workspace
  let previewServers = PreviewServers()
  let controls = Controls()
  let privateDesktop = PrivateDesktop(accounts: DesktopTools.readAccounts)
  private(set) lazy var desktopPane = DesktopPane(desktop: privateDesktop)
  private var windows: [ProjectWindowController] = []
  private var conversations: [ConversationController] { windows.flatMap(\.conversations) }
  private let sessionMenus = SessionMenuDelegate()
  private let controlMenus = ControlsMenuDelegate()
  private var projectPanel: NSOpenPanel?
  /// The projects the project menus list, with their status.
  var listing: ProjectListing { projectListing(workspace.projects, open: windows.map(\.project), recent: NSDocumentController.shared.recentDocumentURLs, scratch: workspace.scratchDirectory) }

  /// A headless check passes a workspace that runs a stand-in CLI and keeps its records elsewhere.
  init(workspace: Workspace = Workspace(recordsDirectory: URL.applicationSupportDirectory.appending(path: "Theseus"))) {
    self.workspace = workspace
    super.init()
    Markdown.codeButtons = CodeButtonsView.attachment
    workspace.hostServers = { [unowned self] session in HostTools.servers(for: session, app: self) }

    // Sessions launched while the Private Desktop is on are told about it.
    keepCurrent(self) { app in
      let desktop = app.privateDesktop.isOn ? "\n" + DesktopTools.prompt(user: app.privateDesktop.user) : ""
      app.workspace.appendSystemPrompt = HostTools.prompt + desktop
    }
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    NSApp.mainMenu = makeMainMenu(projectMenus: self, sessionMenus: sessionMenus, controlMenus: controlMenus)
  }

  /// Launch opens only the windows state restoration brings back.
  func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
    controls.onFinish = { [unowned self] project, control, run in announce(control, run, in: project) }
    privateDesktop.start()

    // The Dock badge counts the sessions that need input.
    keepCurrent(self) { app in
      let waiting = waitingCount(app.workspace.projects)
      NSApp.dockTile.badgeLabel = waiting == 0 ? nil : "\(waiting)"
    }

    // Follows the sessions a terminal or another app has open, and which ones the desktop app has shown.
    Task {
      while true {
        await workspace.readOwners()
        await workspace.readDesktop()
        try? await Task.sleep(for: .seconds(1))
      }
    }

    Task {
      do {
        try await workspace.reload()
      } catch {
        log.error("Could not scan the Claude projects: \(error.localizedDescription)")
      }
    }
  }

  /// Sessions read while the app was active may take their read place in the sidebars now that nobody is looking.
  func applicationDidResignActive(_ notification: Notification) { SidebarSettings.shared.readInView.removeAll() }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  /// With no window to restore the app shows nothing; File > Open and the Dock menu open a project.
  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

  /// A click on the Dock icon brings back a minimized window when none is showing, and opens nothing.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    let projectWindows = windows.compactMap(\.window)

    // A hidden app's windows are not visible either; unhiding brings them back.
    if sender.isHidden || projectPanel != nil || projectWindows.contains(where: \.isVisible) { return false }

    projectWindows.first(where: \.isMiniaturized)?.deminiaturize(nil)
    return false
  }

  /// The Dock menu lists the projects the project menus do.
  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    let menu = NSMenu()
    let listing = self.listing
    let front = (NSApp.mainWindow?.windowController as? ProjectWindowController)?.project
    menu.items = projectItems([listing.shown, listing.recent], current: front, action: #selector(showProject(_:)), target: self)
    return menu
  }

  /// A folder opened from Finder or the Dock answers an open Open panel, so the panel goes.
  func application(_ application: NSApplication, open urls: [URL]) {
    let folders = urls.filter(\.hasDirectoryPath)
    guard !folders.isEmpty else { return }

    projectPanel?.cancel(nil)

    for url in folders { openConversation(in: url) }
  }

  /// Closes every `claude` process before the app exits, so none is orphaned. Quitting mid-turn stops that turn, so it asks first.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let running = workspace.projects.flatMap(\.sessions).compactMap(\.live).filter(\.isRunning)
    let working = running.filter { $0.state != .idle }.count

    if working > 0 {
      let alert = NSAlert()
      alert.messageText = working == 1 ? "A conversation is still running." : "\(working) conversations are still running."
      alert.informativeText = "Quitting Theseus stops \(working == 1 ? "its turn" : "their turns") where \(working == 1 ? "it is" : "they are"). You can resume \(working == 1 ? "it" : "them") later."
      alert.addButton(withTitle: "Quit")
      alert.addButton(withTitle: "Cancel")

      if alert.runModal() != .alertFirstButtonReturn { return .terminateCancel }
    }

    let engines = running.map(\.engine)
    guard !engines.isEmpty else { return .terminateNow }

    Task {
      await withTaskGroup(of: Void.self) { group in
        for engine in engines {
          group.addTask { await engine.close(timeout: .seconds(2)) }
        }
      }

      sender.reply(toApplicationShouldTerminate: true)
    }

    return .terminateLater
  }

  /// Dev servers the browser started and control runs end with the app.
  func applicationWillTerminate(_ notification: Notification) {
    previewServers.stopAll()
    controls.stopAll()
  }

  // MARK: Projects

  /// Opens a blank conversation in `folder`, in the project's front window when it has one.
  func openConversation(in folder: URL) {
    let project = folder.standardizedFileURL

    if let host = window(for: project) {
      host.newConversation(nil)
      host.window?.makeKeyAndOrderFront(nil)
    } else {
      openWindow(for: project)
    }

    noteOpened(project)
  }

  /// The last project, which New Conversation opens with no window in front, and the front of Open Recent.
  func noteOpened(_ project: URL) {
    UserDefaults.standard.set(project.path, forKey: "LastProject")
    NSDocumentController.shared.noteNewRecentDocumentURL(project)
  }

  /// A new window of `project`, showing `session`'s conversation or a blank one.
  func openWindow(for project: URL, session: Session? = nil) {
    let host = ProjectWindowController(app: self, project: project.standardizedFileURL)

    windows.append(host)
    host.show(ConversationController(app: self, host: host, session: session))
    host.open()
  }

  /// The frontmost window showing the project.
  private func window(for project: URL) -> ProjectWindowController? {
    let path = project.standardizedFileURL.path
    let shown = windows.filter { $0.project.path == path }

    return NSApp.orderedWindows.lazy.compactMap { window in shown.first { $0.window === window } }.first ?? shown.first
  }

  /// The scan restored windows wait for, so they can find their sessions.
  private lazy var firstScan = Task { [workspace] in try? await workspace.reload() }

  /// A project window coming back after a relaunch. A session that no longer exists comes back as a blank conversation,
  /// and a project folder that no longer exists does not come back.
  func restoreWindow(for folder: URL, sessionId: String?, done: @escaping (NSWindow?) -> Void) {
    let project = folder.standardizedFileURL
    var isFolder: ObjCBool = false
    // Scratch's folder appears with its first session started here.
    guard project == workspace.scratchDirectory || FileManager.default.fileExists(atPath: project.path, isDirectory: &isFolder) && isFolder.boolValue else { return done(nil) }

    nonisolated(unsafe) let done = done

    Task {
      var session: Session?

      if let sessionId {
        await firstScan.value
        session = workspace.session(sessionId)
      }

      let host = ProjectWindowController(app: self, project: project)
      windows.append(host)
      host.show(ConversationController(app: self, host: host, session: session))
      done(host.window)
    }
  }

  /// Brings the session's conversation forward where it is on screen, or shows it in `preferred`, the project's front window, or a new
  /// window. A conversation held by a window showing another project moves rather than swap that window's project.
  func showConversation(_ session: Session, in preferred: ProjectWindowController? = nil) {
    let project = session.project?.path ?? session.workingDirectory

    if let open = conversation(for: session) {
      let host = open.isShown ? open.host : preferred ?? window(for: project) ?? open.host

      if host !== open.host { open.host.remove(open) }

      host.show(open)
      host.window?.makeKeyAndOrderFront(nil)
      return
    }

    guard let host = preferred ?? window(for: project) else {
      openWindow(for: project, session: session)
      return
    }

    host.show(ConversationController(app: self, host: host, session: session))
    host.window?.makeKeyAndOrderFront(nil)
  }

  /// The sidebar's Open in New Window: a conversation open elsewhere moves to the new window, since a session has one conversation.
  func showConversationInNewWindow(_ session: Session) {
    let project = session.project?.path ?? session.workingDirectory

    guard let open = conversation(for: session) else {
      openWindow(for: project, session: session)
      return
    }

    let old = open.host
    let host = ProjectWindowController(app: self, project: open.project)

    windows.append(host)
    old.remove(open)
    host.show(open)
    host.open()
  }

  func conversation(for session: Session) -> ConversationController? { conversations.first { $0.session === session } }

  /// A project window closed, and its conversations with it.
  func closed(_ host: ProjectWindowController) {
    windows.removeAll { $0 === host }

    for conversation in host.conversations {
      if let session = conversation.session { privateDesktop.release(session) }
      desktopPane.closed(conversation)
    }
  }

  /// Window > Private Desktop and a conversation's desktop chip: in the sender's window's conversation, or the front one.
  @objc func showPrivateDesktop(_ sender: Any?) {
    let window = (sender as? NSView)?.window ?? NSApp.mainWindow
    desktopPane.show(in: (window?.windowController as? ProjectWindowController)?.current)
  }

  /// File > New Conversation with no project window in front: the last project, or the Open Project panel.
  @objc func newConversation(_ sender: Any?) {
    var isFolder: ObjCBool = false

    guard let path = UserDefaults.standard.string(forKey: "LastProject"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return openProject(sender) }

    openConversation(in: URL(filePath: path, directoryHint: .isDirectory))
  }

  @objc func openProject(_ sender: Any?) {
    if let projectPanel { return projectPanel.makeKeyAndOrderFront(sender) }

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

  @objc func openRecentProject(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    openConversation(in: url)
  }

  /// The Projects menu and the Dock menu: brings forward a window showing the project, else swaps the main window to it as the sidebar's
  /// pull-down does, else opens a window.
  @objc func showProject(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    if let host = window(for: url) {
      host.window?.makeKeyAndOrderFront(nil)
      return
    }

    guard let main = NSApp.mainWindow?.windowController as? ProjectWindowController else { return openConversation(in: url) }

    main.switchProject(sender)
  }

  /// A project menu item's Option alternate.
  @objc func showProjectInNewWindow(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    openWindow(for: url)
    noteOpened(url)
  }

  // MARK: Projects and Open Recent

  /// The Projects menu lists the project menus' groups, with a check on the front window's project. Open Recent lists the recent
  /// folders, newest first, with the same strips and badges.
  func menuNeedsUpdate(_ menu: NSMenu) {
    let listing = self.listing
    let front = (NSApp.mainWindow?.windowController as? ProjectWindowController)?.project

    if menu.title == "Projects" {
      menu.items = projectItems([listing.shown, listing.recent], current: front, action: #selector(showProject(_:)), target: self, newWindow: #selector(showProjectInNewWindow(_:)))

      if menu.numberOfItems == 0 { menu.addItem(withTitle: "No Projects", action: nil, keyEquivalent: "").isEnabled = false }

      return
    }

    let entries = Dictionary((listing.shown + listing.recent).map { ($0.path.path, $0) }) { first, _ in first }
    let recent = NSDocumentController.shared.recentDocumentURLs.compactMap { entries[$0.standardizedFileURL.path] }
    menu.items = projectItems([recent], current: nil, action: #selector(openRecentProject(_:)), target: self)

    if menu.numberOfItems > 0 { menu.addItem(.separator()) }

    menu.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "").target = NSDocumentController.shared
  }

  /// The menus have no shortcuts, so AppKit need not rebuild them to look for one on every key press.
  func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }
}

/// Notifications the model posts with the notify tool, and the ones for control runs that ended unwatched. Clicking one brings its
/// conversation or its project's window forward.
extension AppDelegate: UNUserNotificationCenterDelegate {
  /// Posts a notification for a failure the user has yet to see, or a button of theirs that took ten seconds or more, unless a window
  /// showing that project's controls is in front.
  private func announce(_ control: Control, _ run: ControlRun, in project: ProjectControls) {
    guard case .finished(let exitCode, let duration) = run.state else { return }

    let tookLong = control.kind == .button && !run.isDismissed && !run.wasStopped && duration >= .seconds(10)
    let isWatched = NSApp.isActive && windows.contains { $0.window?.isMainWindow == true && $0.controls.project === project }
    guard run.needsAttention || tookLong, !isWatched else { return }

    let content = UNMutableNotificationContent()
    content.title = run.failed ? "\(control.title) \(control.kind == .toggle ? "Quit" : "Failed")" : "\(control.title) Finished"
    content.subtitle = project.project.lastPathComponent
    content.body = run.lastLine ?? "Exit code \(exitCode)"
    content.sound = .default
    content.userInfo = ["project": project.project.path]

    Task {
      let center = UNUserNotificationCenter.current()
      guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }

      try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let id = response.notification.request.content.userInfo["session"] as? String
    let project = response.notification.request.content.userInfo["project"] as? String

    await MainActor.run {
      if let project, let host = window(for: URL(filePath: project, directoryHint: .isDirectory)) {
        NSApp.activate()
        return host.window?.makeKeyAndOrderFront(nil) ?? ()
      }

      guard let id, let session = workspace.session(id) else { return }

      NSApp.activate()
      showConversation(session)
    }
  }

  /// Shown while Theseus is active too, unless the conversation it is about is the key window.
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    let id = notification.request.content.userInfo["session"] as? String

    return await MainActor.run {
      let isKey = id.flatMap { workspace.session($0) }.flatMap(conversation(for:)).map { $0.isShown && $0.window?.isKeyWindow == true } == true
      return isKey ? [] : [.banner, .sound]
    }
  }
}
