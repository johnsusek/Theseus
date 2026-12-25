import AppKit
import AppletHost
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import TheseusCore

/// What the agent does around an applet's conversations. While a turn runs in any of them, the host builds nothing on a save, so a half
/// written change never reaches the applet's windows; `build` builds on Claude's word, and the turn's end builds once more when the
/// sources changed since. A conversation that asks a question brings up the panel, and a manifest that asks for more than the applet was
/// granted puts a card in it. Each turn saves a version as it starts, when the folder changed since the last, and one as it ends, named by
/// its prompt.
@MainActor
final class AppletSessions {
  private unowned let agent: AppletAgent
  /// The conversations that run a turn, by session id, with their applet folders.
  private var running: [String: (folder: URL, session: Session)] = [:]
  /// The applet folders whose conversations wait on the person.
  private var asking: Set<URL> = []

  init(agent: AppletAgent) { self.agent = agent }

  private var host: DockHost { agent.host }

  func start() { keepCurrent(self) { $0.follow() } }

  /// The applet conversations that work or wait now. A subagent's session counts toward its applet's turn but saves no version of its own.
  private func follow() {
    var working: [String: (folder: URL, session: Session)] = [:]
    var waiting: Set<URL> = []

    for project in agent.workspace.projects {
      let folder = project.path.standardizedFileURL

      for session in project.sessions {
        let state = session.activityState

        if state.isBusy { working[session.id] = (folder, session) }

        if state == .waiting { waiting.insert(folder) }
      }
    }

    let folders = Set(working.values.map(\.folder))
    let before = Set(running.values.map(\.folder))

    for folder in folders.subtracting(before) { hold(folder, true) }

    for (id, entry) in working where running[id] == nil && entry.session.agent == nil { commit(entry.folder, AppletVersions.editsMessage) }

    for (id, entry) in running where working[id] == nil && entry.session.agent == nil {
      let turn = entry.session.transcript.turns.last

      commit(entry.folder, AppletVersions.message(forPrompt: turn?.prompt?.text ?? ""), prompt: turn?.promptId)
    }

    for folder in before.subtracting(folders) {
      hold(folder, false)
      refreshCards(for: folder)
    }

    // The panel comes up on the conversation that asks, which may be a trigger's run working out of sight.
    for folder in waiting.subtracting(asking) {
      guard let session = working.values.first(where: { $0.folder == folder && $0.session.activityState == .waiting })?.session else { continue }

      agent.panels.show(session.agentRoot ?? session)
    }

    running = working
    asking = waiting
    host.isWorking = !working.isEmpty
  }

  private func hold(_ folder: URL, _ held: Bool) {
    do {
      try host.hold(AppletBundle.id(of: folder), held)
    } catch {
      log.error("Builds of \(folder.path, privacy: .public) not held: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Saves a version of the applet's folder, after what was queued before it.
  private func commit(_ folder: URL, _ message: String, prompt: String? = nil) {
    Task { [host] in
      do {
        try await host.commit(AppletBundle.id(of: folder), message, prompt: prompt)
      } catch {
        log.error("Version of \(folder.path, privacy: .public) not saved: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Whether a turn runs in one of the applet's conversations.
  func isRunning(_ folder: URL) -> Bool { running.values.contains { $0.folder == folder.standardizedFileURL } }

  /// The banner's button: a new conversation in the panel, with the compiler's errors as its prompt.
  func fixBuild(_ folder: URL, _ problem: String) {
    guard !isRunning(folder) else { return }

    let panel = agent.panels.panel(for: folder)

    agent.panels.show(folder)
    panel.newConversation(nil)
    panel.current?.send("The applet's newest sources do not build. Fix them, then call build until it succeeds.\n\n\(problem)")
  }

  /// Shows the panel's cards for what the applet's manifest asks beyond its grants and for a trigger that waits for approval, or takes
  /// them away when nothing waits.
  func refreshCards(for folder: URL) {
    guard let window = agent.panels.open(for: folder)?.window else { return }

    agent.triggers.refreshCard(for: folder)
    AppletPanelCard.show(.grant, pendingGrantLines(of: folder), button: String(localized: .Shared.requestAllow), in: window) { [weak self] in
      guard let self else { return }

      do {
        try grant(folder, in: window)
      } catch {
        window.presentError(error)
      }

      refreshCards(for: folder)
    }
  }

  /// A line for each capability the manifest declares that the applet was not granted.
  func pendingGrantLines(of folder: URL) -> [String] {
    do {
      let pending = host.decisions.readable?.pendingGrants(of: folder, manifest: try ManifestCheck(folder: folder).manifest) ?? [:]
      guard !pending.isEmpty else { return [] }

      let grants = AppletGrants(declared: pending)
      let lines = grants.capabilities.sorted { $0.rawValue < $1.rawValue }.map { capability in
        switch capability {
        case .open: String(localized: .appletApprovalLinks)
        case .internet: String(localized: .appletApprovalInternet)
        case .ask: String(localized: .appletApprovalAsk)
        }
      }

      return lines + (grants.unknown.isEmpty ? [] : [String(localized: .appletApprovalNewer)])
    } catch {
      log.error("Manifest of \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  /// The person's click on the card: the applet is granted every capability its manifest declares now that this agent knows, and the
  /// running applet gets them at once. A bundle that could not be written for them shows its error on `window`.
  private func grant(_ folder: URL, in window: NSWindow) throws {
    let key = ArtifactRegistry.key(for: folder)
    let known = (try ManifestCheck(folder: folder).manifest.capabilities ?? [:]).filter { AppletCapability(rawValue: $0.key) != nil }

    guard host.decisions.edit({ $0.artifacts[key, default: .init()].granted = known }) else { throw ToolFailure(host.decisions.notice ?? String(localized: .appletApprovalNotSaved)) }

    host.registryChanged()
    Task {
      do {
        try await agent.bundles.grantsChanged(of: folder)
      } catch {
        log.error("Applet bundle of \(folder.path, privacy: .public) not written for its grants: \(error.localizedDescription, privacy: .public)")
        window.presentError(error)
      }
    }
  }
}
