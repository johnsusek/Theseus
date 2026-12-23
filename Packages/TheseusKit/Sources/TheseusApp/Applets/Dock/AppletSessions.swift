import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// What Theseus does around an applet's conversations. While a turn runs in any of them, the agent builds nothing on a save, so a half
/// written change never reaches the applet's windows; `build` builds on Claude's word, and the turn's end builds once more when the
/// sources changed since. A conversation that asks a question brings up the panel, and a manifest that asks for more than the applet was
/// granted puts a card in it. Each turn saves a version as it starts, when the folder changed since the last, and one as it ends, named by
/// its prompt.
@MainActor
public final class AppletSessions {
  private unowned let services: AppServices
  /// The conversations that run a turn, by session id, with their applet folders' paths.
  private var running: [String: (folder: String, session: Session)] = [:]
  /// The applet folders whose conversations wait on the person, by path.
  private var asking: Set<String> = []

  init(services: AppServices) { self.services = services }

  private var processes: AppletProcesses { services.appletProcesses }

  public func start() {
    keepCurrent(self) { $0.follow() }
    services.appletTriggers.start()
    processes.onEvent = { [weak self] folder, event in self?.handle(event, of: folder) }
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

    for path in folders.subtracting(before) { processes.hold(URL(filePath: path, directoryHint: .isDirectory), true) }

    for (id, entry) in working where running[id] == nil && entry.session.agent == nil {
      processes.commit(URL(filePath: entry.folder, directoryHint: .isDirectory), AppletVersions.editsMessage)
    }

    for (id, entry) in running where working[id] == nil && entry.session.agent == nil { saveTurn(of: entry.session, in: URL(filePath: entry.folder, directoryHint: .isDirectory)) }

    for path in before.subtracting(folders) {
      let folder = URL(filePath: path, directoryHint: .isDirectory)

      processes.hold(folder, false)
      refreshCard(for: folder)
    }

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

    processes.commit(folder, AppletVersions.message(forPrompt: turn?.prompt?.text ?? ""), prompt: turn?.promptId)
  }

  /// Whether a turn runs in one of the applet's conversations.
  func isRunning(_ folder: URL) -> Bool { running.values.contains { $0.folder == folder.standardizedFileURL.path } }

  private func handle(_ event: AppletProcesses.Event, of folder: URL) {
    switch event {
    case .connected:
      // An agent that just started holds no builds, so it hears of a turn that runs now.
      processes.hold(folder, isRunning(folder))
      services.appletTriggers.connected(folder)
    case .ended:
      services.appletPanels.ended(folder)
      services.appletTriggers.ended(folder)
    case .activation(let active, let frame):
      services.appletPanels.activated(folder, active: active, frame: frame)
    case .showPanel(let frame):
      services.appletPanels.show(folder, beside: frame)
    case .fixBuild(let problem):
      fixBuild(folder, problem)
    case .approveTrigger(let path):
      services.appletTriggers.approve(path, in: folder)
    case .imported(let path):
      services.appletTriggers.imported(path, into: folder)
    }
  }

  /// The banner's button: a new conversation in the panel, with the compiler's errors as its prompt.
  private func fixBuild(_ folder: URL, _ problem: String) {
    guard !isRunning(folder) else { return }

    services.appletPanels.show(folder)

    let panel = services.appletPanels.panel(for: folder)

    panel.newConversation(nil)
    panel.current?.send("The applet's newest sources do not build. Fix them, then call build until it succeeds.\n\n\(problem)")
  }

  /// Shows the panel's cards for what the applet's manifest asks beyond its grants and for a trigger that waits for approval, or takes
  /// them away when nothing waits.
  func refreshCard(for folder: URL) {
    guard let panel = services.appletPanels.open(for: folder) else { return }

    let trust = services.applets.trust
    let lines = trust.pendingGrantLines(of: folder)

    services.appletTriggers.refreshCard(for: folder)
    AppletPanelCard.show(.grant, lines, button: String(localized: .appletGrantAllow), in: panel) { [weak self] in
      guard let self else { return }

      do {
        try trust.grantApplet(folder)
      } catch {
        panel.presentError(error)
      }

      refreshCard(for: folder)
    }
  }
}
