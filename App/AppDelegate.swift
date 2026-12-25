import AppKit
import ClaudeWorkspace
import CoreSpotlight
import Sparkle
import TheseusApp
import TheseusCore
import TheseusRenderer
import TheseusStorage
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, AppActions {
  private let workspace: Workspace
  private let services: AppServices
  private let notifications: AppNotifications
  private let quit: QuitCoordinator
  #if DEBUG
  /// Stopped in Debug, so a dev copy in /Applications never offers to replace itself with a release.
  private let updater = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
  #else
  private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
  #endif
  private let sessionMenus = SessionMenuDelegate()
  private let viewMenus = ViewMenuDelegate()
  private let serverMenus = ServersMenuDelegate()
  private lazy var bookmarkMenus = BookmarksMenuDelegate(services: services)
  private lazy var appletMenus = OpenAppletMenuDelegate(services: services)
  private lazy var settings = SettingsWindowController(services: services)
  private lazy var projectsWindow = ProjectsWindowController(services: services)

  override init() {
    let modelServers = ModelServerCatalog()
    // The applets in the Dock have their conversations in the agent, which lists only theirs.
    workspace = Workspace(recordsDirectory: AppPaths.support, summaryCache: AppPaths.caches.appending(path: "transcript-summaries-v1.plist"), customModels: modelServers, scope: .outsideLibrary)
    services = AppServices(workspace: workspace, modelServers: modelServers)
    notifications = AppNotifications(services: services)
    quit = QuitCoordinator(services: services)
    super.init()
    workspace.authorizeLaunch = ProjectTrust.require
    workspace.hostServers = { [unowned services] session in HostTools.servers(for: session, services: services) }
    workspace.appendSystemPrompt = HostTools.prompt
    workspace.onPlanUsage = services.accountUsage.take
    keepCurrent(workspace) { workspace in workspace.promptSuggestions = GeneralSettings.shared.promptSuggestions }
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    NSWindow.allowsAutomaticWindowTabbing = false
    let checkForUpdates = NSMenuItem(title: String(localized: .menuAppCheckForUpdates), action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
    checkForUpdates.target = updater
    NSApp.mainMenu = makeMainMenu(checkForUpdates: checkForUpdates, recentMenus: self, appletMenus: appletMenus, sessionMenus: sessionMenus, viewMenus: viewMenus, serverMenus: serverMenus, bookmarkMenus: bookmarkMenus)
    // The delegate must be set before launch finishes, or a notification click that launched the app is dropped. Creating the
    // center checks the app's signature on the main thread, which Security flags, but a later set would lose that click.
    UNUserNotificationCenter.current().delegate = notifications
  }

  /// Launch opens the project windows that were open at quit, or the Projects window when there are none and the launch opened nothing else.
  func applicationDidFinishLaunching(_ notification: Notification) {
    services.previewServers.onFailure = { [unowned notifications] server in notifications.announce(server) }
    services.previewServers.stopLeftovers()
    // A crash or force quit leaves running CLIs behind, which the first owner read stops; their turns resume here.
    workspace.onLeftoverStopped = { [unowned quit] session in quit.resumeCutOffTurn(session) }
    // Claude's own saves keep the vouch of the artifacts the user lets Claude read and control.
    workspace.onFileWritten = { [unowned services] file in services.applets.trust.sessionWrote(file) }
    services.triggers.start()
    services.appletProcesses.start(triggers: services.triggers)
    notifications.start()
    services.headGestures.start()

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
    services.sessionStores.viewer.reloadIfUnreadable()
    let restored = services.windows.restoreWindows(after: firstScan)
    // A launch to open a folder, a link or a notification is not the default one.
    let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false

    if !restored, isDefaultLaunch { showProjects(nil) }

    quit.resumeQuitTurns(after: firstScan)
    Task { await reportUnreadableWorkspaceFiles() }

    Task { [services] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .seconds(60))
        } catch {
          return
        }

        services.windows.closeIdleProcesses()
      }
    }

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

  /// Launch shows the Projects window in place of an untitled file.
  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

  /// A click on the Dock icon brings back a minimized window when none is showing, and opens nothing.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    services.windows.reopen(isAppHidden: sender.isHidden)
    return false
  }

  /// Applet links install or open an applet once the first scan is done; folders open a conversation.
  func application(_ application: NSApplication, open urls: [URL]) {
    let links = urls.filter { $0.scheme == AppletLink.scheme }

    if !links.isEmpty {
      Task {
        await firstScan.value

        for link in links { await services.appletInstaller.open(link) }
      }
    }

    let folders = urls.filter { $0.isFileURL && $0.hasDirectoryPath }
    guard !folders.isEmpty else { return }

    // Read in a task, so a folder that launched the app does not start the scan before launch starts the tasks that precede it.
    services.windows.open(folders, after: Task { await firstScan.value })
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { quit.shouldTerminate(sender) }

  func applicationWillTerminate(_ notification: Notification) { quit.willTerminate() }

  /// The scan restored windows wait for, so they can find their sessions.
  private lazy var firstScan = Task { [workspace] in
    do {
      try await workspace.reload()
    } catch {
      log.error("Could not scan the Claude projects: \(error.localizedDescription, privacy: .public)")
    }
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

    let drafts = services.sessionStores.drafts.files.map { ($0.url, $0.readError) }

    for (file, error) in [(services.sessionStores.viewer.url, services.sessionStores.viewer.readError), (services.projectStates.url, services.projectStates.readError), (services.favoritePrompts.url, services.favoritePrompts.readError)] + drafts {
      guard let error else { continue }

      let alert = NSAlert()
      alert.messageText = String(localized: .savedStateUnreadable)
      alert.informativeText = file.path + "\n" + error.localizedDescription + "\n\n" + String(localized: .savedStateUnreadableReopen)
      alert.addButton(withTitle: String(localized: .commonOk))
      alert.addButton(withTitle: String(localized: .recordsShowInFinder))

      if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }
  }

  // MARK: Menu commands

  /// File > Quick Conversation: the floating Scratch window.
  @objc func showQuickConversation(_ sender: Any?) { services.windows.showQuickConversation() }

  /// File > New Conversation with no project window in front.
  @objc func newConversation(_ sender: Any?) { services.windows.newConversation() }

  @objc func openProject(_ sender: Any?) { services.windows.openProject() }

  @objc func openRecentProject(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    services.windows.openConversation(in: url)
  }

  /// Every project item in Open Recent and the Dock menu.
  @objc func showProject(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }

    services.windows.showProject(at: url)
  }

  @objc func showSettings(_ sender: Any?) { settings.showWindow(sender) }

  @objc func showProjects(_ sender: Any?) { projectsWindow.showWindow(sender) }

  @objc func editBookmarks(_ sender: Any?) { projectsWindow.show(.bookmarks) }

  @objc func togglePromptSuggestions(_ sender: Any?) { GeneralSettings.shared.promptSuggestions.toggle() }

  @objc func toggleSingleWindow(_ sender: Any?) { services.windows.setSingleWindow(!GeneralSettings.shared.singleWindow) }

  @objc func newTheseusApplet(_ sender: Any?) { services.newTheseusApplet() }

  @objc func openApplet(_ sender: NSMenuItem) { services.openApplet(sender) }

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

  func menuNeedsUpdate(_ menu: NSMenu) { menu.items = projectItems([services.windows.recentProjects], action: #selector(openRecentProject(_:)), target: self) }

  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    let menu = NSMenu()
    menu.items = projectItems([services.windows.recentProjects], action: #selector(showProject(_:)), target: self)
    return menu
  }

  /// Open Recent has no shortcuts, so AppKit need not rebuild it to look for one on every key press.
  func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }
}

extension AppDelegate: NSMenuItemValidation {
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(closeTabOrWindow(_:)) { return NSApp.keyWindow != nil }

    if menuItem.action == #selector(togglePauseAllTriggers(_:)) { menuItem.state = services.triggers.registry.pausedAll ? .on : .off }

    if menuItem.action == #selector(togglePromptSuggestions(_:)) { menuItem.state = GeneralSettings.shared.promptSuggestions ? .on : .off }

    if menuItem.action == #selector(toggleSingleWindow(_:)) { menuItem.state = GeneralSettings.shared.singleWindow ? .on : .off }

    if menuItem.action == #selector(increaseImageSize(_:)) { return TranscriptSettings.shared.imageSize < TranscriptSettings.imageSizes.upperBound }

    if menuItem.action == #selector(decreaseImageSize(_:)) { return TranscriptSettings.shared.imageSize > 0 }

    if menuItem.action == #selector(resetImageSize(_:)) { return TranscriptSettings.shared.imageSize != TranscriptSettings.defaultImageSize }

    return true
  }
}
