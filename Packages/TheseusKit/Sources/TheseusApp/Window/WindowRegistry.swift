import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore

/// The open project windows and the quick conversation's window: finds, opens and lists them and their conversations for code that
/// works across windows, saves the list on every change and opens it again at launch. Made by `AppServices` at first use.
@MainActor @Observable
public final class WindowRegistry {
  private static let savedWindowsKey = "OpenWindows"
  /// Standardized project paths to when a window last opened them, for Open Recent.
  private static let projectOpenedKey = "ProjectOpenedAt"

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
  @ObservationIgnored private var projectPanel: NSOpenPanel?
  /// Set while the windows open at the last quit come back, so their half-restored state is not saved over the saved list.
  @ObservationIgnored private var isRestoring = false
  @ObservationIgnored private var isSaveScheduled = false

  init(services: AppServices) {
    self.services = services
  }

  /// Every conversation open in a project window, the quick conversation or an app's panel.
  var conversations: [ConversationController] { (all + (quick.map { [$0] } ?? []) + services.appPanels.controllers).flatMap(\.conversations) }
  /// The projects shown in a window.
  var openProjects: [URL] { all.map(\.project) }

  /// The projects Open Recent lists, most recently opened first.
  public var recentProjects: [ProjectEntry] {
    let opened = UserDefaults.standard.dictionary(forKey: Self.projectOpenedKey) as? [String: Date] ?? [:]
    return TheseusCore.recentProjects(services.workspace.projects, open: openProjects, opened: opened) { FileManager.default.fileExists(atPath: $0.path) }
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

  /// Saves the open project windows, front to back, for the next launch to open again. It saves on every change rather than at quit,
  /// so the windows come back after the app is killed or crashes. Changes in one pass save once.
  func saveWindows() {
    guard !isRestoring, !isSaveScheduled else { return }

    isSaveScheduled = true

    Task {
      isSaveScheduled = false
      let open = all.sorted { ($0.window?.orderedIndex ?? 0) < ($1.window?.orderedIndex ?? 0) }.map(\.saved)

      do {
        UserDefaults.standard.set(try JSONEncoder().encode(open), forKey: Self.savedWindowsKey)
      } catch {
        log.error("Could not save the open windows: \(error.localizedDescription)")
      }
    }
  }

  /// Opens the project windows that were open at quit, in their frames and front to back, once `firstScan` has found their sessions.
  /// A session that no longer exists comes back as a blank conversation, and a project folder that no longer exists does not come back.
  public func restoreWindows(after firstScan: Task<Void, Never>) {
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
      all.append(host)
      return (host, entry)
    }

    guard !restoring.isEmpty else {
      isRestoring = false
      return
    }

    Task {
      await firstScan.value

      var placed: [NSPoint] = []

      for (host, entry) in restoring where all.contains(where: { $0 === host }) {
        var session = entry.session.flatMap(services.workspace.session)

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

  /// Opens a blank conversation in `folder`, in the project's front window when it has one.
  public func openConversation(in folder: URL) {
    let project = folder.standardizedFileURL

    // A library app is no project; it opens as the app.
    if AppBundle.isApp(project) {
      Task {
        do {
          try await services.appHost.open(project)
        } catch {
          presentAppError(error, as: String(localized: .appOpenFailed(name: services.artifacts.name(of: project))))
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

  /// Folders opened from Finder or the Dock answer an open Open panel, so the panel goes. A folder that launched the app waits for
  /// `firstScan`, since its conversation saves records.json and would replace the records the scan has not read yet.
  public func open(_ folders: [URL], after firstScan: Task<Void, Never>) {
    projectPanel?.cancel(nil)

    Task {
      await firstScan.value

      for url in folders { openConversation(in: url) }
    }
  }

  /// A new window of `project`, showing `session`'s conversation or a blank one.
  @discardableResult
  func openWindow(for project: URL, session: Session? = nil) -> ProjectWindowController {
    let host = ProjectWindowController(services: services, project: project.standardizedFileURL)
    var opened = UserDefaults.standard.dictionary(forKey: Self.projectOpenedKey) ?? [:]
    opened[project.standardizedFileURL.path] = Date()
    UserDefaults.standard.set(opened, forKey: Self.projectOpenedKey)

    all.append(host)
    host.navigator.show(ConversationController(services: services, host: host, session: session))
    host.open()
    return host
  }

  /// Brings the session's conversation forward where it is open, or shows it in `preferred`, the project's front window, or a new window.
  func showConversation(_ session: Session, in preferred: ProjectWindowController? = nil) {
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

    all.append(host)
    old.navigator.remove(open)
    host.navigator.show(open)
    host.open()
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
    host.navigator.show(ConversationController(services: services, host: host, session: nil))
    host.open()
  }

  /// A blank conversation in the last project, or the Open panel.
  public func newConversation() {
    var isFolder: ObjCBool = false

    guard let path = UserDefaults.standard.string(forKey: "LastProject"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { return openProject() }

    openConversation(in: URL(filePath: path, directoryHint: .isDirectory))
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

  /// A project window closed, and its conversations with it.
  func closed(_ host: ProjectWindowController) {
    all.removeAll { $0 === host }
  }
}
