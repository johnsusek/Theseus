import AppKit
import ClaudeWorkspace
import TheseusCore

/// What Theseus does around an app's conversations. While a turn runs in any of them, saving a Swift file builds nothing, so a half
/// written change never reaches the app's windows; `build` builds on Claude's word, and the turn's end builds once more when the
/// sources changed since. Outside a turn a save builds at once. Sources that do not build outside a turn put a banner in the app's
/// windows, whose button starts a conversation to fix them. A conversation that asks a question brings up the panel, and a manifest
/// that asks for more than the app was granted puts a card in it.
@MainActor
final class AppSessions {
  private unowned let app: AppDelegate
  /// The app folders whose conversations run a turn, and those whose conversations wait on the person, by path.
  private var running: Set<String> = []
  private var asking: Set<String> = []
  /// What each app's banner says now, by folder path, so a build's progress does not resend it.
  private var banners: [String: String] = [:]

  init(app: AppDelegate) { self.app = app }

  private var loader: ExtensionLoader { app.extensionLoader }

  func start() {
    keepCurrent(self) { $0.follow() }
    app.appHost.onEvent = { [weak self] folder, event in self?.handle(event, of: folder) }
  }

  /// The app folders with a session that works or waits now.
  private func follow() {
    var working: Set<String> = []
    var waiting: Set<String> = []

    for project in app.workspace.projects where LocalArtifacts.isInLibrary(project.path) && AppBundle.isApp(project.path) {
      let path = project.path.standardizedFileURL.path
      let states = project.sessions.map(\.activityState)

      if states.contains(where: { $0 != .idle }) { working.insert(path) }

      if states.contains(.waiting) { waiting.insert(path) }
    }

    for path in working.subtracting(running) { turnStarted(URL(filePath: path, directoryHint: .isDirectory)) }

    for path in running.subtracting(working) { turnEnded(URL(filePath: path, directoryHint: .isDirectory)) }

    for path in waiting.subtracting(asking) { app.appPanels.show(URL(filePath: path, directoryHint: .isDirectory)) }

    running = working
    asking = waiting
  }

  /// Whether a turn runs in one of the app's conversations.
  private func isRunning(_ folder: URL) -> Bool { running.contains(folder.standardizedFileURL.path) }

  private func turnStarted(_ folder: URL) {
    let loaded = loader.load(folder)

    loaded.build.isHeld = true
    watch(loaded)
    showBanner(for: loaded)
  }

  private func turnEnded(_ folder: URL) {
    let loaded = loader.load(folder)

    loaded.build.isHeld = false
    refreshCard(for: folder)

    Task {
      await loaded.build.current()
      showBanner(for: loaded)
    }
  }

  private func handle(_ event: AppHost.Event, of folder: URL) {
    switch event {
    case .connected:
      let loaded = loader.load(folder)

      loaded.build.isHeld = isRunning(folder)
      banners[folder.path] = nil
      watch(loaded)
      showBanner(for: loaded)

      // A new app has nothing to show but its panel.
      if ExtensionSources.files(in: folder).isEmpty { app.appPanels.show(folder) }
    case .ended:
      app.appPanels.ended(folder)
    case .shell(.activation(let active, let frame)):
      app.appPanels.activated(folder, active: active, frame: frame)
    case .shell(.showPanel(let frame)):
      app.appPanels.show(folder, beside: frame)
    case .shell(.fixBuild):
      fixBuild(folder)
    }
  }

  private func watch(_ loaded: LoadedExtension) { loaded.observe(self) { [weak self, weak loaded] in if let loaded { self?.showBanner(for: loaded) } } }

  /// Tells the app's windows whether its newest sources fail to build while no turn runs.
  private func showBanner(for loaded: LoadedExtension) {
    let path = loaded.folder.path
    var problem: String?

    if !loaded.build.isHeld, case .failed(let diagnostics, let output) = loaded.build.result {
      let errors = diagnostics.filter { $0.severity == .error }

      problem = errors.isEmpty ? output : LoadedExtension.text(errors)
    }

    guard banners[path] != problem, let process = loader.appProcess(of: loaded.folder)?.runner else { return }

    banners[path] = problem
    process.setBuildProblem(problem)
  }

  /// The banner's button: a new conversation in the panel, with the compiler's errors as its prompt.
  private func fixBuild(_ folder: URL) {
    guard let problem = banners[folder.standardizedFileURL.path], !isRunning(folder) else { return }

    app.appPanels.show(folder)

    let panel = app.appPanels.panel(for: folder)

    panel.newConversation(nil)
    panel.current?.send("The app's newest sources do not build. Fix them, then call build until it succeeds.\n\n\(problem)")
  }

  /// Shows the panel's card for what the app's manifest asks beyond its grants, or takes it away when nothing waits.
  func refreshCard(for folder: URL) {
    guard let panel = app.appPanels.open(for: folder) else { return }

    let lines = loader.pendingGrantLines(of: folder)

    AppGrantCard.show(lines, in: panel) { [weak self] in
      guard let self else { return }

      do {
        try loader.grantApp(folder)
      } catch {
        panel.presentError(error)
      }

      refreshCard(for: folder)
    }
  }
}
