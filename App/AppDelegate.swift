import AppKit
import ClaudeWorkspace
import CoreSpotlight
import Sparkle
import TheseusCore
import TheseusRenderer
import TheseusStorage
import TheseusUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, AppWindows, AppActions {
  private let workspace: Workspace
  /// Made in `init`, as it needs the delegate as its `windows`.
  private lazy var services = AppServices(workspace: workspace, windows: self)
  private lazy var requestNotifications = RequestNotifications(workspace: workspace)
  #if DEBUG
  /// Stopped in Debug, so a dev copy in /Applications never offers to replace itself with a release.
  private let updater = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
  #else
  private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
  #endif
  private let projectWindows = ProjectWindows()
  /// The open project windows, observable through `keepCurrent`.
  private var windows: [ProjectWindowController] {
    get { projectWindows.all }
    set {
      projectWindows.all = newValue
      saveWindows()
      services.watchProjectFiles()
    }
  }
  var all: [ProjectWindowController] { windows }
  /// The quick conversation's window, kept for the app's life once made, so it comes back as it was left.
  private var quick: ProjectWindowController?
  var conversations: [ConversationController] { (windows + (quick.map { [$0] } ?? []) + services.appPanels.controllers).flatMap(\.conversations) }
  private let sessionMenus = SessionMenuDelegate()
  private let viewMenus = ViewMenuDelegate()
  private let serverMenus = ServersMenuDelegate()
  private lazy var bookmarkMenus = BookmarksMenuDelegate(services: services)
  private lazy var appMenus = OpenAppMenuDelegate(services: services)
  private lazy var settings = SettingsWindowController(services: services)
  private lazy var projectsWindow = ProjectsWindowController(services: services)
  private var projectPanel: NSOpenPanel?
  private static let savedWindowsKey = "OpenWindows"
  /// Sessions that were mid-turn at quit.
  private static let resumeKey = "ResumeAtLaunch"
  /// Standardized project paths to when a window last opened them, for Open Recent.
  private static let projectOpenedKey = "ProjectOpenedAt"
  /// Sessions that were waiting on a permission, question or plan approval at quit.
  private static let resumeWaitingKey = "ResumeWaitingAtLaunch"
  private static let resumeWorkingPrompt = "The app was quit while you were working. Please continue from where you left off."
  private static let resumeWaitingPrompt = "The app was quit while your last request to the user (a permission, question or plan approval) was waiting. It was never answered, so nothing was approved. Make the same request again and wait for the answer."
  /// Set while the windows open at the last quit come back, so their half-restored state is not saved over the saved list.
  private var isRestoring = false
  private var isSaveScheduled = false
  /// The projects shown in a window.
  var openProjects: [URL] { windows.map(\.project) }

  /// A headless check passes a workspace that runs a stand-in CLI and keeps its records, folders and launches elsewhere. The Viewer
  /// state, links, attached paths, server records and search index stay in `AppPaths.support`.
  init(workspace: Workspace = Workspace(recordsDirectory: AppPaths.support, summaryCache: AppPaths.caches.appending(path: "transcript-summaries-v1.plist"), notes: .standard, customModels: ModelServerStore())) {
    self.workspace = workspace
    super.init()
    let services = services
    workspace.authorizeLaunch = ProjectTrust.require
    workspace.hostServers = { [unowned services] session in HostTools.servers(for: session, services: services) }
    workspace.appendSystemPrompt = HostTools.prompt(notes:)
    workspace.confinement = AppConfinement.hook(guide: AppTools.guide)
    workspace.onPlanUsage = services.accountUsage.take
    keepCurrent(workspace) { workspace in workspace.promptSuggestions = GeneralSettings.shared.promptSuggestions }
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    NSWindow.allowsAutomaticWindowTabbing = false
    let checkForUpdates = NSMenuItem(title: String(localized: .menuAppCheckForUpdates), action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
    checkForUpdates.target = updater
    NSApp.mainMenu = makeMainMenu(checkForUpdates: checkForUpdates, recentMenus: self, appMenus: appMenus, sessionMenus: sessionMenus, viewMenus: viewMenus, serverMenus: serverMenus, bookmarkMenus: bookmarkMenus)
    // The delegate must be set before launch finishes, or a notification click that launched the app is dropped. Creating the
    // center checks the app's signature on the main thread, which Security flags, but a later set would lose that click.
    UNUserNotificationCenter.current().delegate = self
  }

  /// Launch opens only the project windows that were open at quit.
  func applicationDidFinishLaunching(_ notification: Notification) {
    Task.detached {
      do {
        _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
      } catch {
        log.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
      }
    }
    services.previewServers.onFailure = { [unowned self] server in announce(server) }
    services.previewServers.stopLeftovers()
    // A crash or force quit leaves running CLIs behind, which the first owner read stops; their turns resume here.
    workspace.onLeftoverStopped = { [unowned self] session in resumeCutOffTurn(session, prompt: Self.resumeWorkingPrompt) }
    // Claude's own saves keep the vouch of the artifacts the user lets Claude read and control.
    workspace.onFileWritten = { [unowned services] file in services.extensionLoader.trust.sessionWrote(file) }
    services.triggers.start()
    services.appSessions.start()
    services.appHost.start()
    requestNotifications.start()

    keepCurrent(services) { $0.pruneProjectFiles() }

    // The Dock badge counts the sessions that need input.
    keepCurrent(services) { services in
      let waiting = services.workspaceAttention.counts[.waiting]
      NSApp.dockTile.badgeLabel = waiting == 0 ? nil : "\(waiting)"
    }

    Task { [workspace] in await followOwners(workspace) }

    Task { [workspace] in
      let directory = workspace.desktopSessionsDirectory
      let desktopId = "com.anthropic.claudefordesktop"
      let center = NSWorkspace.shared.notificationCenter
      let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
      let watch = Task {
        for await _ in treeChanges(in: directory, matching: directory) { continuation.yield() }
      }
      // The session the desktop app showed last counts as on screen only while that app runs.
      let launches = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map { name in
        Task {
          for await note in center.notifications(named: name) where (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == desktopId {
            continuation.yield()
          }
        }
      }
      defer {
        watch.cancel()
        launches.forEach { $0.cancel() }
      }

      for await _ in changes {
        await workspace.readDesktop(appIsRunning: !NSRunningApplication.runningApplications(withBundleIdentifier: desktopId).isEmpty)
      }
    }

    _ = firstScan
    services.viewerStore.reloadUnreadableFiles()
    restoreWindows()
    resumeQuitTurns()
    Task { await reportUnreadableWorkspaceFiles() }

    // A test run hosts its tests in the app, which must not write the real index.
    guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }

    Task {
      await firstScan.value
      services.search.start()
    }
  }

  /// A conversation turn, artifact or trigger picked in system Spotlight.
  func application(_ application: NSApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
    Task {
      await firstScan.value
      _ = services.search.open(userActivity)
    }
    return userActivity.activityType == CSSearchableItemActionType
  }

  /// Sessions read while the app was active may take their read place in the sidebars now that nobody is looking.
  func applicationDidResignActive(_ notification: Notification) { SidebarSettings.shared.readInView.removeAll() }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  /// With no window to restore the app shows nothing; File > Open and the Dock menu's recent folders open a project.
  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

  /// A click on the Dock icon brings back a minimized window when none is showing, and opens nothing.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    let projectWindows = windows.compactMap(\.window)

    // A hidden app's windows are not visible either; unhiding brings them back.
    if sender.isHidden || projectPanel != nil || projectWindows.contains(where: \.isVisible) { return false }

    projectWindows.first(where: \.isMiniaturized)?.deminiaturize(nil)
    return false
  }

  /// A folder opened from Finder or the Dock answers an open Open panel, so the panel goes. A folder that launched the app waits for
  /// the first scan, since its conversation saves records.json and would replace the records the scan has not read yet.
  func application(_ application: NSApplication, open urls: [URL]) {
    let links = urls.filter { $0.scheme == AppLink.scheme }

    if !links.isEmpty {
      Task {
        await firstScan.value

        for link in links { await services.appInstaller.open(link) }
      }
    }

    let folders = urls.filter { $0.isFileURL && $0.hasDirectoryPath }
    guard !folders.isEmpty else { return }

    projectPanel?.cancel(nil)

    Task {
      await firstScan.value

      for url in folders { openConversation(in: url) }
    }
  }

  /// Closes every `claude` process and stops every dev server before the app exits, so none is orphaned. Quitting mid-turn asks first,
  /// then saves those sessions for the next launch to resume, as the desktop app does.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // A turn waiting on a permission, question or plan approval is in progress too.
    let busy = runningLive().filter { $0.state != .idle }.compactMap(\.session)

    if let first = busy.first {
      let alert = NSAlert()
      alert.messageText = busy.count == 1 ? String(localized: .quitRunningOne) : String(localized: .quitRunningMany(count: busy.count))
      alert.informativeText = String(localized: busy.count == 1 ? .quitRunningDetailOne : .quitRunningDetailMany)
      alert.addButton(withTitle: String(localized: .quitConfirm))
      alert.addButton(withTitle: String(localized: .commonCancel))
      alert.addButton(withTitle: String(localized: .quitShowConversation))

      switch alert.runModal() {
      case .alertFirstButtonReturn: break
      case .alertThirdButtonReturn:
        showConversation(first)
        return .terminateCancel
      default: return .terminateCancel
      }
    }

    Task {
      for conversation in conversations {
        guard await conversation.viewer.drafts.confirmClosing(in: nil) else {
          sender.reply(toApplicationShouldTerminate: false)
          return
        }
      }

      // Read only now: a turn may have finished, or started, while the alerts were open.
      let running = runningLive()
      let working = running.filter { $0.state == .running && $0.pendingPermissions.isEmpty }.compactMap(\.session).map(\.id)
      let waiting = running.compactMap(\.session).filter { $0.activityState == .waiting }.map(\.id)
      let sheet = showQuitSheet()
      async let servers: Void = services.previewServers.stopForQuit(grace: .seconds(1.5))

      await withTaskGroup(of: Void.self) { group in
        for engine in running.map(\.engine) {
          group.addTask { await engine.close(timeout: .seconds(2)) }
        }
      }

      await servers
      await services.viewerStore.flush()
      // Apps run only while Theseus does, and quit before it so none asks the agent to start it again.
      let apps = services.appHost.connectedFolders
      await services.appHost.quitAll()
      await services.appHistory.commitAll(apps)
      UserDefaults.standard.set(working, forKey: Self.resumeKey)
      UserDefaults.standard.set(waiting, forKey: Self.resumeWaitingKey)
      sender.reply(toApplicationShouldTerminate: true)
      // Kept until the reply, which exits the app.
      withExtendedLifetime(sheet) {}
    }

    return .terminateLater
  }

  private func runningLive() -> [LiveSession] { workspace.projects.flatMap(\.sessions).compactMap(\.live).filter(\.isRunning) }

  func applicationWillTerminate(_ notification: Notification) {
    for window in windows { window.closeTerminals() }

    quick?.closeTerminals()
    services.extensionLoader.quit()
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

  /// Opens a blank conversation in `folder`, in the project's front window when it has one.
  func openConversation(in folder: URL) {
    let project = folder.standardizedFileURL

    // A library app is no project; it opens as the app.
    if AppBundle.isApp(project) {
      Task {
        do {
          try await services.appHost.open(project)
        } catch {
          presentAppError(error, as: String(localized: .appOpenFailed(name: services.extensionLoader.name(of: project))))
        }
      }
      return
    }

    if let host = window(for: project) {
      host.newConversation(nil)
      host.window?.makeKeyAndOrderFront(nil)
    } else {
      openWindow(for: project)
    }

    UserDefaults.standard.set(project.path, forKey: "LastProject")
  }

  /// A new window of `project`, showing `session`'s conversation or a blank one.
  @discardableResult
  func openWindow(for project: URL, session: Session?) -> ProjectWindowController {
    let host = ProjectWindowController(services: services, project: project.standardizedFileURL)
    var opened = UserDefaults.standard.dictionary(forKey: Self.projectOpenedKey) ?? [:]
    opened[project.standardizedFileURL.path] = Date()
    UserDefaults.standard.set(opened, forKey: Self.projectOpenedKey)

    windows.append(host)
    host.navigator.show(ConversationController(services: services, host: host, session: session))
    host.open()
    return host
  }

  /// The frontmost window showing the project.
  func window(for project: URL) -> ProjectWindowController? {
    let path = project.standardizedFileURL.path
    let shown = windows.filter { $0.project.path == path }

    return NSApp.orderedWindows.lazy.compactMap { window in shown.first { $0.window === window } }.first ?? shown.first
  }

  /// Continues the turns that quitting cut off, with the prompt and origin the desktop app sends, so the transcript shows it as a notice.
  /// A turn that was waiting on the user is told its request went unanswered, so Claude asks again rather than take a relaunch as consent.
  private func resumeQuitTurns() {
    let working = UserDefaults.standard.stringArray(forKey: Self.resumeKey) ?? []
    let waiting = UserDefaults.standard.stringArray(forKey: Self.resumeWaitingKey) ?? []
    UserDefaults.standard.removeObject(forKey: Self.resumeKey)
    UserDefaults.standard.removeObject(forKey: Self.resumeWaitingKey)
    guard !working.isEmpty || !waiting.isEmpty else { return }

    Task {
      await firstScan.value

      for session in working.compactMap(workspace.session) { resumeCutOffTurn(session, prompt: Self.resumeWorkingPrompt) }

      for session in waiting.compactMap(workspace.session) { resumeCutOffTurn(session, prompt: Self.resumeWaitingPrompt) }
    }
  }

  private func resumeCutOffTurn(_ session: Session, prompt: String) {
    Task {
      do {
        let live = try await workspace.open(session, configure: GeneralSettings.configureLaunch)
        try await live.send(prompt, initiator: .quitAutoResume)
      } catch {
        log.error("Could not resume \(session.id): \(error.localizedDescription)")
        let content = UNMutableNotificationContent()
        content.title = String(localized: .notificationResumeFailed)
        content.subtitle = session.title ?? session.lastPrompt ?? ""
        content.body = error.localizedDescription
        content.userInfo = ["session": session.id]

        do {
          try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        } catch {
          log.error("Resume failure notification not posted: \(error.localizedDescription, privacy: .public)")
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
      return
    }

    await MainActor.run { TranscriptLevels.shared.prune { workspace.session($0) != nil } }
  }

  /// Reports unreadable workspace files whose writes are blocked.
  private func reportUnreadableWorkspaceFiles() async {
    await firstScan.value
    for (file, problem) in [(workspace.recordsURL, workspace.recordsError), (workspace.foldersURL, workspace.foldersError)] {
      guard let problem else { continue }

      let alert = NSAlert()
      if file == workspace.recordsURL {
        alert.messageText = String(localized: .recordsUnreadable)
        alert.informativeText = String(localized: .recordsUnreadableDetail(error: problem.localizedDescription))
      } else {
        alert.messageText = String(localized: .foldersUnreadable)
        alert.informativeText = String(localized: .foldersUnreadableDetail(error: problem.localizedDescription))
      }
      alert.addButton(withTitle: String(localized: .commonOk))
      alert.addButton(withTitle: String(localized: .recordsShowInFinder))

      if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    for (file, error) in services.viewerStore.readErrors.sorted(by: { $0.key.path < $1.key.path }) {
      let alert = NSAlert()
      alert.messageText = String(localized: .viewerStateUnreadable)
      alert.informativeText = file.path + "\n" + error.localizedDescription + "\n\n" + String(localized: .viewerStateUnreadableReopen)
      alert.addButton(withTitle: String(localized: .commonOk))
      alert.addButton(withTitle: String(localized: .recordsShowInFinder))

      if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }
  }

  /// Opens the project windows that were open at quit, in their frames and front to back, once the scan has found their sessions. A
  /// session that no longer exists comes back as a blank conversation, and a project folder that no longer exists does not come back.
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
      let project = URL(filePath: entry.project, directoryHint: .isDirectory).standardizedFileURL
      var isFolder: ObjCBool = false
      guard FileManager.default.fileExists(atPath: project.path, isDirectory: &isFolder), isFolder.boolValue else { return nil }

      let host = ProjectWindowController(services: services, project: project)
      windows.append(host)
      return (host, entry)
    }

    guard !restoring.isEmpty else {
      isRestoring = false
      return
    }

    Task {
      await firstScan.value

      var placed: [NSPoint] = []

      for (host, entry) in restoring where windows.contains(where: { $0 === host }) {
        var session = entry.session.flatMap(workspace.session)

        if let restored = session, conversation(for: restored) != nil { session = nil }

        if host.current == nil || session != nil { host.navigator.show(ConversationController(services: services, host: host, session: session)) }

        host.panelShowsActivity = entry.showsActivity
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

  /// Brings the session's conversation forward where it is open, or shows it in `preferred`, the project's front window, or a new window.
  func showConversation(_ session: Session, in preferred: ProjectWindowController?) {
    if let open = conversation(for: session) {
      open.host.navigator.show(open)

      if case .appPanel = open.host.style { return services.appPanels.show(open.host.project) }

      open.host.window?.makeKeyAndOrderFront(nil)
      return
    }

    let project = ((session.agentRoot ?? session).project?.path ?? session.workingDirectory).standardizedFileURL

    // An app's conversations show in its panel.
    if AppBundle.isApp(project) {
      let panel = services.appPanels.panel(for: project)

      panel.navigator.show(ConversationController(services: services, host: panel, session: session))
      services.appPanels.show(project)
      return
    }

    guard let host = preferred?.project == project ? preferred : window(for: project) else {
      openWindow(for: project, session: session)
      return
    }

    host.navigator.show(ConversationController(services: services, host: host, session: session))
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
    let host = ProjectWindowController(services: services, project: old.project)

    windows.append(host)
    old.navigator.remove(open)
    host.navigator.show(open)
    host.open()
  }

  func conversation(for session: Session) -> ConversationController? { conversations.first { $0.session === session } }

  /// A project window closed, and its conversations with it.
  func closed(_ host: ProjectWindowController) {
    windows.removeAll { $0 === host }
  }

  /// File > Quick Conversation: the floating Scratch window, made with a blank conversation the first time.
  @objc func showQuickConversation(_ sender: Any?) {
    if let quick {
      quick.window?.makeKeyAndOrderFront(nil)
      quick.window?.makeFirstResponder(quick.current?.focusView)
      return
    }

    let host = ProjectWindowController(services: services, project: workspace.scratchDirectory, style: .quick)
    quick = host
    host.navigator.show(ConversationController(services: services, host: host, session: nil))
    host.open()
  }

  /// File > New Conversation with no project window in front.
  @objc func newConversation(_ sender: Any?) { newConversation() }

  /// The last project, or the Open panel.
  func newConversation() {
    var isFolder: ObjCBool = false

    guard let path = UserDefaults.standard.string(forKey: "LastProject"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return openProject(nil) }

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

  /// Every project item in Open Recent and the Dock menu.
  @objc func showProject(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    showProject(at: url)
  }

  /// Brings `preferred` forward when it shows the project, else the project's front window, or opens one.
  @discardableResult
  func showProject(at url: URL, preferring preferred: ProjectWindowController?) -> ProjectWindowController {
    let project = url.standardizedFileURL
    guard let host = preferred?.project == project ? preferred : window(for: project) else { return openWindow(for: project) }

    host.window?.makeKeyAndOrderFront(nil)
    return host
  }

  // MARK: Menu commands

  @objc func showSettings(_ sender: Any?) { settings.showWindow(sender) }

  @objc func showProjects(_ sender: Any?) { projectsWindow.showWindow(sender) }

  @objc func editBookmarks(_ sender: Any?) { settings.show(.bookmarks) }

  @objc func newTheseusApp(_ sender: Any?) { services.newTheseusApp() }

  @objc func openApp(_ sender: NSMenuItem) { services.openApp(sender) }

  @objc func togglePauseAllTriggers(_ sender: Any?) { services.triggers.togglePausedAll() }

  @objc func answerRow(_ sender: NSControl) { services.answer(sender) }

  /// File > Close in a window with no Viewer, or a Viewer with no unpinned tabs to close.
  @objc func closeTabOrWindow(_ sender: Any?) { NSApp.keyWindow?.performClose(sender) }

  @objc func increaseTranscriptFontSize(_ sender: Any?) { TranscriptSettings.shared.step(by: 1) }
  @objc func decreaseTranscriptFontSize(_ sender: Any?) { TranscriptSettings.shared.step(by: -1) }
  @objc func resetTranscriptFontSize(_ sender: Any?) { TranscriptSettings.shared.size = TranscriptSettings.defaultSize }
  @objc func increaseImageSize(_ sender: Any?) { TranscriptSettings.shared.stepImages(by: 1) }
  @objc func decreaseImageSize(_ sender: Any?) { TranscriptSettings.shared.stepImages(by: -1) }
  @objc func resetImageSize(_ sender: Any?) { TranscriptSettings.shared.imageSize = TranscriptSettings.defaultImageSize }

  // MARK: Open Recent

  var recentProjects: [ProjectEntry] {
    let opened = UserDefaults.standard.dictionary(forKey: Self.projectOpenedKey) as? [String: Date] ?? [:]
    return TheseusCore.recentProjects(workspace.projects, open: openProjects, opened: opened) { FileManager.default.fileExists(atPath: $0.path) }
  }

  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = projectItems([recentProjects], action: #selector(openRecentProject(_:)), target: self) }

  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    let menu = NSMenu()
    menu.items = projectItems([recentProjects], action: #selector(showProject(_:)), target: self)
    return menu
  }

  /// Open Recent has no shortcuts, so AppKit need not rebuild it to look for one on every key press.
  func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }
}

extension AppDelegate: NSMenuItemValidation {
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(closeTabOrWindow(_:)) { return NSApp.keyWindow != nil }

    if menuItem.action == #selector(togglePauseAllTriggers(_:)) { menuItem.state = services.triggers.registry.pausedAll ? .on : .off }

    if menuItem.action == #selector(increaseImageSize(_:)) { return TranscriptSettings.shared.imageSize < TranscriptSettings.imageSizes.upperBound }

    if menuItem.action == #selector(decreaseImageSize(_:)) { return TranscriptSettings.shared.imageSize > 0 }

    if menuItem.action == #selector(resetImageSize(_:)) { return TranscriptSettings.shared.imageSize != TranscriptSettings.defaultImageSize }

    return true
  }
}

/// Notifications the model posts with the notify tool, the ones for dev servers that quit unwatched, new trigger files, and requests a
/// session waits on. Clicking one brings its conversation or its project's window forward, or asks to approve the trigger; a request's
/// buttons and reply field answer it without bringing Theseus forward.
extension AppDelegate: UNUserNotificationCenterDelegate {
  /// Posts a notification for a server that quit on its own, unless a window showing that project is in front.
  private func announce(_ server: PreviewServers.Run) {
    let isWatched = NSApp.isActive && windows.contains { $0.window?.isMainWindow == true && $0.servers.project == server.project }
    guard !isWatched else { return }

    let content = UNMutableNotificationContent()
    content.title = String(localized: .notificationServerQuit(server: server.name))
    content.subtitle = server.project.lastPathComponent
    content.body = server.menuStatus(now: .now) ?? ""
    content.sound = .default
    content.userInfo = ["project": server.project.path, "server": server.job.name, "isTask": server.job.isTask]

    Task {
      let center = UNUserNotificationCenter.current()

      do {
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
        try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
      } catch {
        log.error("Server notification for \(server.name, privacy: .public) not posted: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let userInfo = response.notification.request.content.userInfo
    let id = userInfo["session"] as? String
    let project = userInfo["project"] as? String
    let trigger = userInfo["trigger"] as? String
    let server = userInfo["server"] as? String
    let isTask = userInfo["isTask"] as? Bool ?? false
    let action = response.actionIdentifier
    let reply = (response as? UNTextInputNotificationResponse)?.userText

    if action != UNNotificationDefaultActionIdentifier, action != UNNotificationDismissActionIdentifier, let id {
      let request = userInfo["request"] as? String ?? ""
      let turn = userInfo["turn"] as? String ?? ""
      let choices = userInfo["choices"] as? [String] ?? []
      return await MainActor.run { requestNotifications.answer(action: action, session: id, request: request, turn: turn, choices: choices, reply: reply) }
    }

    await MainActor.run {
      if let trigger, let project {
        NSApp.activate()
        return showProject(at: URL(filePath: project, directoryHint: .isDirectory)).triggerApproval.approveTrigger(at: trigger)
      }

      // A server's window may have closed since, so the project opens again on the run that failed.
      if let project {
        NSApp.activate()
        let host = showProject(at: URL(filePath: project, directoryHint: .isDirectory))

        if let server { host.servers.panel?.showLog(isTask ? .task(server) : .server(server)) }

        return
      }

      guard let id, let session = workspace.session(id) else { return }

      NSApp.activate()
      showConversation(session)
    }
  }

  /// Called only while Theseus is frontmost, where notifications stay hidden; they still reach Notification Center.
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.list] }
}
