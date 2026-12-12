import AppKit
import ClaudeWorkspace
import CoreSpotlight
import Sparkle
import TheseusCore
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let workspace: Workspace
  private(set) lazy var previewServers = PreviewServers(records: workspace.recordsURL.deletingLastPathComponent().appending(path: "servers"))
  private(set) lazy var viewerStore = ViewerStore(directory: workspace.recordsURL.deletingLastPathComponent())
  let localArtifacts = LocalArtifacts()
  let triggers = Triggers()
  private let menuOverlay = MenuOverlay()
  #if DEBUG
  /// Stopped in Debug, so a dev copy in /Applications never offers to replace itself with a release.
  let updater = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
  #else
  let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
  #endif
  private(set) lazy var search = Search(app: self)
  private(set) lazy var attachedPaths = AttachedPaths(directory: workspace.recordsURL.deletingLastPathComponent())
  private(set) var windows: [ProjectWindowController] = [] { didSet { saveWindows() } }
  var conversations: [ConversationController] { windows.flatMap(\.conversations) }
  private let sessionMenus = SessionMenuDelegate()
  private let serverMenus = ServersMenuDelegate()
  private lazy var historyMenus = HistoryMenuDelegate(app: self)
  private lazy var moveMenus = MoveToWindowMenu(app: self)
  private(set) lazy var settings = SettingsWindowController(app: self)
  private var projectPanel: NSOpenPanel?
  private static let savedWindowsKey = "OpenWindows"
  /// Sessions that were mid-turn at quit.
  private static let resumeKey = "ResumeAtLaunch"
  /// Set while the windows open at the last quit come back, so their half-restored state is not saved over the saved list.
  private var isRestoring = false
  /// Set while folders opened from Finder or the Dock wait for the first scan, so a launch they started does not also open Scratch.
  private var isOpeningFolders = false
  private var isSaveScheduled = false
  /// Every project of every window.
  var openProjects: [URL] { windows.flatMap { $0.projects.all.map(\.project) } }

  /// A headless check passes a workspace that runs a stand-in CLI and keeps its records elsewhere.
  init(workspace: Workspace = Workspace(recordsDirectory: URL.applicationSupportDirectory.appending(path: "Theseus"))) {
    self.workspace = workspace
    super.init()
    workspace.hostServers = { [unowned self] session in HostTools.servers(for: session, app: self) }
    workspace.appendSystemPrompt = HostTools.prompt
    keepCurrent(workspace) { workspace in workspace.promptSuggestions = GeneralSettings.shared.promptSuggestions }
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    NSWindow.allowsAutomaticWindowTabbing = false
    NSApp.mainMenu = makeMainMenu(updater: updater, recentMenus: self, historyMenus: historyMenus, moveMenus: moveMenus, sessionMenus: sessionMenus, serverMenus: serverMenus)
  }

  /// Launch opens only the project windows that were open at quit.
  func applicationDidFinishLaunching(_ notification: Notification) {
    // Creating the center checks the app's signature, which Security flags when it runs on the main thread.
    Task.detached { [self] in
      let center = UNUserNotificationCenter.current()
      center.delegate = self
      _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }
    previewServers.onFailure = { [unowned self] server in announce(server) }
    previewServers.stopLeftovers()
    localArtifacts.startAll()
    triggers.start()
    menuOverlay.start()

    // The Dock badge counts the sessions that need input.
    keepCurrent(self) { app in
      let waiting = waitingCount(app.workspace.projects)
      NSApp.dockTile.badgeLabel = waiting == 0 ? nil : "\(waiting)"
    }

    Task { [workspace] in await followOwners(workspace) }

    Task { [workspace] in
      let directory = workspace.desktopSessionsDirectory

      for await _ in treeChanges(in: directory.deletingLastPathComponent().deletingLastPathComponent(), matching: directory) {
        await workspace.readDesktop()
      }
    }

    _ = firstScan
    restoreWindows()
    resumeQuitTurns()

    // A test run hosts its tests in the app, which must not write the real index.
    guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }

    Task {
      await firstScan.value
      search.start()
    }
  }

  /// A conversation turn, artifact or trigger picked in system Spotlight.
  func application(_ application: NSApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
    Task {
      await firstScan.value
      _ = search.open(userActivity)
    }
    return userActivity.activityType == CSSearchableItemActionType
  }

  /// Sessions read while the app was active may take their read place in the sidebars now that nobody is looking.
  func applicationDidResignActive(_ notification: Notification) { SidebarSettings.shared.readInView.removeAll() }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  /// With no window to restore the app opens Scratch itself, in `restoreWindows`.
  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

  /// A click on the Dock icon brings back a minimized window when none is showing, or opens Scratch when there is no window at all.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    let projectWindows = windows.compactMap(\.window)

    // A hidden app's windows are not visible either; unhiding brings them back.
    if sender.isHidden || projectPanel != nil || projectWindows.contains(where: \.isVisible) { return false }

    if projectWindows.isEmpty {
      openConversation(in: workspace.scratchDirectory)
      return false
    }

    projectWindows.first(where: \.isMiniaturized)?.deminiaturize(nil)
    return false
  }

  /// A folder opened from Finder or the Dock answers an open Open panel, so the panel goes. A folder that launched the app waits for
  /// the first scan, since its conversation saves records.json and would replace the records the scan has not read yet.
  func application(_ application: NSApplication, open urls: [URL]) {
    // The Efficiency widget opens `theseus://stats`.
    if urls.contains(where: { $0.scheme == "theseus" && $0.host() == "stats" }) { showStats(nil) }

    let folders = urls.filter(\.hasDirectoryPath)
    guard !folders.isEmpty else { return }

    projectPanel?.cancel(nil)
    isOpeningFolders = true

    Task {
      await firstScan.value

      for url in folders { openConversation(in: url) }

      isOpeningFolders = false
    }
  }

  /// Closes every `claude` process and stops every dev server before the app exits, so none is orphaned. A session mid-turn is saved
  /// for the next launch to resume, as the desktop app does.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let running = workspace.projects.flatMap(\.sessions).compactMap(\.live).filter(\.isRunning)
    let working = running.filter { $0.state == .running }.compactMap(\.session?.id)
    let engines = running.map(\.engine)

    Task {
      for conversation in conversations {
        guard await conversation.viewer.confirmClosingFileDrafts(in: nil) else {
          sender.reply(toApplicationShouldTerminate: false)
          return
        }
      }

      async let servers: Void = previewServers.stopForQuit(grace: .seconds(1.5))

      await withTaskGroup(of: Void.self) { group in
        for engine in engines {
          group.addTask { await engine.close(timeout: .seconds(2)) }
        }
      }

      // Closing a blank conversation removes the folder Scratch made for it.
      for session in conversations.filter(\.isBlank).compactMap(\.session) { try? await workspace.close(session) }

      await servers
      UserDefaults.standard.set(working, forKey: Self.resumeKey)
      sender.reply(toApplicationShouldTerminate: true)
    }

    return .terminateLater
  }

  func applicationWillTerminate(_ notification: Notification) {
    for window in windows { window.closeTerminals() }
  }

  /// Saves the open project windows, front to back, for the next launch to open again. It saves on every change rather than at quit,
  /// so the windows come back after the app is killed or crashes. Changes in one pass save once.
  func saveWindows() {
    guard !isRestoring, !isSaveScheduled else { return }

    isSaveScheduled = true

    Task {
      isSaveScheduled = false
      let open = windows.sorted { ($0.window?.orderedIndex ?? 0) < ($1.window?.orderedIndex ?? 0) }.map(\.saved)

      do {
        UserDefaults.standard.set(try JSONEncoder().encode(open), forKey: Self.savedWindowsKey)
      } catch {
        log.error("Could not save the open windows: \(error.localizedDescription)")
      }
    }
  }

  // MARK: Projects

  /// Opens a blank conversation in `folder`, in the window the placement rule picks. Scratch opens a window of its own.
  func openConversation(in folder: URL) {
    let project = folder.standardizedFileURL

    if project == workspace.scratchDirectory {
      openWindow(for: project)
      return
    }

    if let host = host(for: project) {
      host.newConversation(in: project)
      host.window?.makeKeyAndOrderFront(nil)
    } else {
      openWindow(for: project)
    }

    UserDefaults.standard.set(project.path, forKey: "LastProject")
  }

  /// A new window of `project`, showing `session`'s conversation or a blank one.
  @discardableResult
  func openWindow(for project: URL, session: Session? = nil) -> ProjectWindowController {
    let host = ProjectWindowController(app: self, project: project.standardizedFileURL)

    windows.append(host)
    host.show(ConversationController(app: self, host: host, project: host.project, session: session))
    host.open()
    return host
  }

  /// A window of `project` that is not on screen yet and has no conversation, for conversations moving to it. Scratch's row moved
  /// this way keeps a sidebar, since it can bring several conversations.
  func newWindow(for project: URL, isLoneScratch: Bool = false) -> ProjectWindowController {
    let host = ProjectWindowController(app: self, project: project.standardizedFileURL, isLoneScratch: isLoneScratch)
    windows.append(host)
    return host
  }

  /// The project windows front to back, the ones not on screen last.
  private var orderedWindows: [ProjectWindowController] {
    let ordered = NSApp.orderedWindows.compactMap { window in windows.first { $0.window === window } }
    return ordered + windows.filter { host in !ordered.contains { $0 === host } }
  }

  /// The window the placement rule puts `project` in, which may not hold it yet, or nil for a new window.
  private func host(for project: URL, preferred: ProjectWindowController? = nil) -> ProjectWindowController? {
    let ordered = orderedWindows
    let snapshot = ordered.map { PlacedWindow(projects: $0.projects.all.map(\.project.path), shown: $0.project.path, collects: $0.collects, isLoneScratch: $0.isLoneScratch) }

    switch placement(of: project.standardizedFileURL.path, in: snapshot, preferred: ordered.firstIndex { $0 === preferred }) {
    case .select(let index), .add(let index): return ordered[index]
    case .newWindow: return nil
    }
  }

  /// The frontmost window showing the project, else the frontmost holding it. Lone Scratch windows are left out.
  func window(for project: URL) -> ProjectWindowController? {
    let path = project.standardizedFileURL.path
    let ordered = orderedWindows.filter { !$0.isLoneScratch }

    return ordered.first { $0.project.path == path } ?? ordered.first { $0.projects.holding(project) != nil }
  }

  /// Continues the turns that quitting cut off, with the prompt and origin the desktop app sends, so the transcript shows it as a notice.
  private func resumeQuitTurns() {
    let ids = UserDefaults.standard.stringArray(forKey: Self.resumeKey) ?? []
    UserDefaults.standard.removeObject(forKey: Self.resumeKey)
    guard !ids.isEmpty else { return }

    Task {
      await firstScan.value

      for session in ids.compactMap(workspace.session) {
        Task {
          do {
            let live = try await workspace.open(session, configure: configureLaunch)
            try await live.send("The app was quit while you were working. Please continue from where you left off.", initiator: .quitAutoResume)
          } catch {
            log.error("Could not resume \(session.id): \(error.localizedDescription)")
            let content = UNMutableNotificationContent()
            content.title = String(localized: .notificationResumeFailed)
            content.subtitle = session.title ?? session.lastPrompt ?? ""
            content.body = error.localizedDescription
            content.userInfo = ["session": session.id]
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
          }
        }
      }
    }
  }

  /// The scan restored windows wait for, so they can find their sessions.
  private lazy var firstScan = Task { [workspace] in
    do {
      try await workspace.reload()
    } catch {
      log.error("Could not scan the Claude projects: \(error.localizedDescription)")
    }
  }

  /// Opens the project windows that were open at quit, in their frames and front to back, once the scan has found their sessions. A
  /// session that no longer exists comes back as a blank conversation, and a project folder that no longer exists does not come back.
  /// With no window to bring back, Scratch opens.
  private func restoreWindows() {
    var saved: [SavedWindow] = []

    do {
      if let data = UserDefaults.standard.data(forKey: Self.savedWindowsKey) { saved = try JSONDecoder().decode([SavedWindow].self, from: data) }
    } catch {
      log.error("Could not read the windows open at quit: \(error.localizedDescription)")
    }

    isRestoring = true
    // The windows count as open before the scan, so opening a folder from Finder meanwhile finds its window instead of making another.
    let restoring = saved.reversed().compactMap { entry -> (ProjectWindowController, SavedWindow)? in
      let kept = entry.projects.map { (url: URL(filePath: $0.path, directoryHint: .isDirectory).standardizedFileURL, session: $0.session) }.filter { project in
        var isFolder: ObjCBool = false
        // Scratch's folder appears with its first session started here.
        return project.url == workspace.scratchDirectory || FileManager.default.fileExists(atPath: project.url.path, isDirectory: &isFolder) && isFolder.boolValue
      }
      guard let first = kept.first else { return nil }

      let host = ProjectWindowController(app: self, project: first.url, isLoneScratch: entry.isLoneScratch && kept.count == 1)

      for project in kept { host.hold(project.url).restoreSession = project.session }

      host.sidebar.collapsedProjects = Set(entry.collapsed)
      host.projects.filters.messageAge = entry.messageAge
      host.projects.filters.changedFilesOnly = entry.changedFilesOnly

      windows.append(host)
      return (host, entry)
    }

    // Scratch's conversation saves records.json too, so it waits for the scan as well. A folder that launched the app opens instead.
    guard !restoring.isEmpty else {
      isRestoring = false

      Task {
        await firstScan.value

        if windows.isEmpty && !isOpeningFolders { openConversation(in: workspace.scratchDirectory) }
      }

      return
    }

    Task {
      await firstScan.value

      var placed: [NSPoint] = []

      // Only the shown project gets a conversation, since a blank one starts a process.
      for (host, entry) in restoring where windows.contains(where: { $0 === host }) {
        host.showProject(host.projects.holding(URL(filePath: entry.shown, directoryHint: .isDirectory)) ?? host.projects.shown)
        var frame = entry.frame

        // A window saved on top of another steps down and right, so neither hides the other.
        while placed.contains(frame.origin) { frame.origin = NSPoint(x: frame.minX + 24, y: frame.minY - 24) }

        placed.append(frame.origin)
        host.window?.setFrame(frame, display: false)

        host.window?.makeKeyAndOrderFront(nil)
      }

      isRestoring = false
      saveWindows()
    }
  }

  /// Brings the session's conversation forward where it is open, or shows it where the placement rule puts its project, `preferred`
  /// when that holds it. A scratch session with no collecting window to go to gets a window of its own.
  func showConversation(_ session: Session, in preferred: ProjectWindowController? = nil) {
    if let open = conversation(for: session) {
      open.host.show(open)
      open.host.window?.makeKeyAndOrderFront(nil)
      return
    }

    let project = ((session.agentRoot ?? session).project?.path ?? session.workingDirectory).standardizedFileURL

    guard let host = host(for: project, preferred: preferred) else {
      openWindow(for: project, session: session)
      return
    }

    host.show(ConversationController(app: self, host: host, project: project, session: session))
    host.window?.makeKeyAndOrderFront(nil)
  }

  /// The sidebar's Open in New Window: a conversation open elsewhere moves to the new window, since a session has one conversation.
  /// One open in a Scratch window, which it already has to itself, comes forward there.
  func showConversationInNewWindow(_ session: Session) {
    let project = session.project?.path ?? session.workingDirectory

    guard let open = conversation(for: session) else {
      openWindow(for: project, session: session)
      return
    }

    if open.host.isLoneScratch { return showConversation(session) }

    let old = open.host
    let host = newWindow(for: open.project, isLoneScratch: open.project.path == workspace.scratchDirectory.path)

    old.remove(open)
    host.show(open)
    host.open()
  }

  func conversation(for session: Session) -> ConversationController? { conversations.first { $0.session === session } }

  func markRead(_ session: Session) throws {
    guard session.isUnread else { return }

    SidebarSettings.shared.readInView.insert(session.id)
    try workspace.markRead(session)
  }

  /// A project window closed, and its conversations with it.
  func closed(_ host: ProjectWindowController) {
    windows.removeAll { $0 === host }
  }

  /// File > New Conversation with no project window in front: the last project, or Scratch.
  @objc func newConversation(_ sender: Any?) {
    var isFolder: ObjCBool = false

    guard let path = UserDefaults.standard.string(forKey: "LastProject"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return newScratchConversation(sender) }

    openConversation(in: URL(filePath: path, directoryHint: .isDirectory))
  }

  /// File > New Scratch Conversation: a conversation in a new folder of its own, in the Scratch row of the window in front when that
  /// window collects, else in a window of its own.
  @objc func newScratchConversation(_ sender: Any?) {
    guard let host = NSApp.mainWindow?.windowController as? ProjectWindowController, host.collects else { return openConversation(in: workspace.scratchDirectory) }

    host.newConversation(in: workspace.scratchDirectory)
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

  /// Every project item in the History menu.
  @objc func showProject(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    showProject(at: url)
  }

  /// Shows the project in the window the placement rule picks, `preferred` when it holds the project, and brings that window forward.
  @discardableResult
  func showProject(at url: URL, preferring preferred: ProjectWindowController? = nil) -> ProjectWindowController {
    let project = url.standardizedFileURL
    guard let host = host(for: project, preferred: preferred) else { return openWindow(for: project) }

    if host.project.path != project.path { host.showProject(host.hold(project)) }

    host.window?.makeKeyAndOrderFront(nil)
    return host
  }

  // MARK: Open Recent

  /// The projects last active, as History lists them, which Open Recent and the Dock menu list too.
  var recentProjects: [ProjectEntry] { historyListing(workspace.projects, open: openProjects, now: .now) { FileManager.default.fileExists(atPath: $0.path) }.projects }

  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = projectItems([recentProjects], current: nil, action: #selector(openRecentProject(_:)), target: self) }

  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    let menu = NSMenu()
    menu.items = projectItems([recentProjects], current: nil, action: #selector(showProject(_:)), target: self)

    if !menu.items.isEmpty { menu.addItem(.separator()) }

    menu.addItem(withTitle: String(localized: .menuWindowArtifacts), action: #selector(showArtifacts(_:)), keyEquivalent: "").target = self
    return menu
  }

  /// Open Recent has no shortcuts, so AppKit need not rebuild it to look for one on every key press.
  func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }
}

/// Notifications the model posts with the notify tool, and the ones for dev servers that quit unwatched. Clicking one brings its
/// conversation or its project's window forward.
extension AppDelegate: UNUserNotificationCenterDelegate {
  /// Posts a notification for a server that quit on its own, unless a window showing that project is in front.
  private func announce(_ server: PreviewServers.Server) {
    let isWatched = NSApp.isActive && windows.contains { $0.window?.isMainWindow == true && $0.servers.project == server.project }
    guard !isWatched else { return }

    let content = UNMutableNotificationContent()
    content.title = String(localized: .notificationServerQuit(server: server.name))
    content.subtitle = server.project.lastPathComponent
    content.body = server.menuStatus(now: .now) ?? ""
    content.sound = .default
    content.userInfo = ["project": server.project.path]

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
      if let project, window(for: URL(filePath: project, directoryHint: .isDirectory)) != nil {
        NSApp.activate()
        showProject(at: URL(filePath: project, directoryHint: .isDirectory))
        return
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
