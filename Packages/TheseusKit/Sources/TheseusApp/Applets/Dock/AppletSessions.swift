import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// What Theseus does around an applet's conversations. While a turn runs in any of them, saving a Swift file builds nothing, so a half
/// written change never reaches the applet's windows; `build` builds on Claude's word, and the turn's end builds once more when the
/// sources changed since. Outside a turn a save builds at once. Sources that do not build outside a turn put a banner in the applet's
/// windows, whose button starts a conversation to fix them. A conversation that asks a question brings up the panel, and a manifest
/// that asks for more than the applet was granted puts a card in it. Each turn saves a version as it starts, when the folder changed since
/// the last, and one as it ends, named by its prompt.
@MainActor
public final class AppletSessions {
  private unowned let services: AppServices
  /// The conversations that run a turn, by session id, with their applet folders' paths.
  private var running: [String: (folder: String, session: Session)] = [:]
  /// The applet folders whose conversations wait on the person, by path.
  private var asking: Set<String> = []
  /// What each applet's banner says now, by folder path, so a build's progress does not resend it.
  private var banners: [String: String] = [:]

  init(services: AppServices) { self.services = services }

  private var runtime: AppletRuntime { services.applets }

  public func start() {
    keepCurrent(self) { $0.follow() }
    services.appletTriggers.start()
    services.appletProcesses.onEvent = { [weak self] folder, event in self?.handle(event, of: folder) }
  }

  /// The applet conversations that work or wait now. A subagent's session counts toward its applet's turn but saves no version of its own.
  private func follow() {
    var working: [String: (folder: String, session: Session)] = [:]
    var waiting: Set<String> = []

    for project in services.workspace.projects where LocalArtifacts.isInLibrary(project.path) && AppletBundle.isDocked(project.path) {
      let path = project.path.standardizedFileURL.path

      for session in project.sessions {
        let state = session.activityState

        if state.isBusy { working[session.id] = (path, session) }

        if state == .waiting { waiting.insert(path) }
      }
    }

    let folders = Set(working.values.map(\.folder))
    let before = Set(running.values.map(\.folder))

    for path in folders.subtracting(before) { turnStarted(URL(filePath: path, directoryHint: .isDirectory)) }

    for (id, entry) in working where running[id] == nil && entry.session.agent == nil {
      services.appletHistory.commit(URL(filePath: entry.folder, directoryHint: .isDirectory), AppletVersions.editsMessage)
    }

    for (id, entry) in running where working[id] == nil && entry.session.agent == nil { saveTurn(of: entry.session, in: URL(filePath: entry.folder, directoryHint: .isDirectory)) }

    for path in before.subtracting(folders) { turnEnded(URL(filePath: path, directoryHint: .isDirectory)) }

    // The panel comes up on the conversation that asks, which may be a trigger's run working out of sight.
    for path in waiting.subtracting(asking) {
      guard let session = working.values.first(where: { $0.folder == path && $0.session.activityState == .waiting })?.session else { continue }

      services.windows.showConversation(session.agentRoot ?? session)
    }

    running = working
    asking = waiting
  }

  /// The version a finished turn saves: its prompt's first line, with the prompt's uuid, which Edit Prompt finds it by.
  private func saveTurn(of session: Session, in folder: URL) {
    let turn = session.transcript.turns.last

    services.appletHistory.commit(folder, AppletVersions.message(forPrompt: turn?.prompt?.text ?? ""), prompt: turn?.promptId)
  }

  /// Whether a turn runs in one of the applet's conversations.
  func isRunning(_ folder: URL) -> Bool { running.values.contains { $0.folder == folder.standardizedFileURL.path } }

  private func turnStarted(_ folder: URL) {
    let loaded = runtime.load(folder)

    loaded.build.isHeld = true
    watch(loaded)
    showBanner(for: loaded)
  }

  private func turnEnded(_ folder: URL) {
    let loaded = runtime.load(folder)

    loaded.build.isHeld = false
    refreshCard(for: folder)

    Task {
      await loaded.build.current()
      showBanner(for: loaded)
    }
  }

  private func handle(_ event: AppletProcesses.Event, of folder: URL) {
    switch event {
    case .connected:
      let loaded = runtime.load(folder)

      loaded.build.isHeld = isRunning(folder)
      banners[folder.path] = nil
      watch(loaded)
      showBanner(for: loaded)

      Task { await services.appletHistory.sendVersions(folder) }
      services.appletTriggers.connected(folder)

      // A new applet has nothing to show but its panel.
      if AppletSources.files(in: folder).isEmpty { services.appletPanels.show(folder) }
    case .ended:
      services.appletPanels.ended(folder)
      services.appletTriggers.ended(folder)
      services.appletHistory.commit(folder, AppletVersions.editsMessage)
    case .shell(.activation(let active, let frame)):
      services.appletPanels.activated(folder, active: active, frame: frame)
    case .shell(.showPanel(let frame)):
      services.appletPanels.show(folder, beside: frame)
    case .shell(.fixBuild):
      fixBuild(folder)
    case .shell(.revert(let id)):
      services.appletHistory.revert(folder, to: id)
    case .shell(.chooseTrigger(let path)):
      services.appletTriggers.choose(path, in: folder)
    case .imported(let path):
      services.appletTriggers.imported(path, into: folder)
    }
  }

  private func watch(_ loaded: LoadedApplet) { loaded.observe(self) { [weak self, weak loaded] in if let loaded { self?.showBanner(for: loaded) } } }

  /// Tells the applet's windows whether its newest sources fail to build while no turn runs.
  private func showBanner(for loaded: LoadedApplet) {
    let path = loaded.folder.path
    var problem: String?

    if !loaded.build.isHeld, case .failed(let diagnostics, let output) = loaded.build.result {
      let errors = diagnostics.filter { $0.severity == .error }

      problem = errors.isEmpty ? output : LoadedApplet.text(errors)
    }

    guard banners[path] != problem, let process = runtime.appletProcess(of: loaded.folder)?.runner else { return }

    banners[path] = problem
    process.setBuildProblem(problem)
  }

  /// The banner's button: a new conversation in the panel, with the compiler's errors as its prompt.
  private func fixBuild(_ folder: URL) {
    guard let problem = banners[folder.standardizedFileURL.path], !isRunning(folder) else { return }

    services.appletPanels.show(folder)

    let panel = services.appletPanels.panel(for: folder)

    panel.newConversation(nil)
    panel.current?.send("The applet's newest sources do not build. Fix them, then call build until it succeeds.\n\n\(problem)")
  }

  /// Shows the panel's cards for what the applet's manifest asks beyond its grants and for a trigger that waits for approval, or takes
  /// them away when nothing waits.
  func refreshCard(for folder: URL) {
    guard let panel = services.appletPanels.open(for: folder) else { return }

    let lines = runtime.trust.pendingGrantLines(of: folder)

    services.appletTriggers.refreshCard(for: folder)
    AppletPanelCard.show(.grant, lines, button: String(localized: .appletGrantAllow), in: panel) { [weak self] in
      guard let self else { return }

      do {
        try runtime.trust.grantApplet(folder)
      } catch {
        panel.presentError(error)
      }

      refreshCard(for: folder)
    }
  }
}
