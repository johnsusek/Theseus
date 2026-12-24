import AppKit
import AppletHost
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusStorage
import Usage

/// The agent's side of the applets in the Dock: the host that runs them, and the workspace, panels, turns and triggers of their Claude
/// conversations, which Theseus takes no part in. Its records, launches, drafts and summary cache are in `AppPaths.agent`, and its
/// workspace lists only the sessions of applets in the Dock.
@MainActor
public final class AppletAgent: DockConversations {
  /// The Theseus.app the agent's helper app is embedded in, whose kit, shell and stub the applets use.
  public let theseus: URL
  let host: DockHost
  let workspace: Workspace
  let stores: SessionStores
  let modelServers: ModelServerCatalog
  let usage = AccountUsage()
  private let service: AppletHostService
  private(set) lazy var panels = AppletPanels(agent: self)
  private(set) lazy var sessions = AppletSessions(agent: self)
  private(set) lazy var triggers = AppletTriggers(agent: self)
  private(set) lazy var bundles = AppletBundles(theseus: theseus, host: host)
  /// What happened to applets before the first scan of their sessions, so a panel opens on a conversation that is there.
  private var early: [(event: DockEvent, folder: URL)]? = []

  /// `helper` is the agent's own app, in Theseus.app's `Contents/Library/LoginItems`.
  public init(helper: URL) {
    let models = ModelServerCatalog()

    theseus = helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    service = AppletHostService(theseus: theseus)
    host = service.host
    modelServers = models
    workspace = Workspace(recordsDirectory: AppPaths.agent, summaryCache: AppPaths.agent.appending(path: "transcript-summaries-v1.plist"), customModels: models, scope: .dockedApplets)
    stores = SessionStores(directory: AppPaths.agent, workspace: workspace)
    host.conversations = self
    workspace.authorizeLaunch = Self.authorize
    workspace.hostServers = { [unowned self] session in [AppletTools.server(for: session, agent: self)] }
    workspace.confinement = AppletConfinement.hook(guide: AppletTools.guide) { [unowned self] folder in profile(of: folder) }
    workspace.onPlanUsage = usage.take
    workspace.onFileWritten = { [unowned self] file in vouchForWrite(of: file) }
  }

  /// What a launch in the applet's folder may use. Every applet runs confined for now.
  func profile(of folder: URL) -> AppletLaunchProfile { .confined }

  /// Every launch is in an applet in the Dock, whose folder the person made or moved there; Claude never starts anywhere else here.
  private static func authorize(_ folder: URL) throws {
    guard AppletBundle.isDocked(folder) else { throw ToolFailure("The agent runs Claude only in applets in the Dock, and \(folder.path) is not one.") }
  }

  /// The Edit and Conversation menus, which the panels' text and commands answer while the applet in front keeps the menu bar.
  public var mainMenu: NSMenu { AgentMenu.make() }

  public func start() {
    service.start()
    sessions.start()
    triggers.start()
    Task { [workspace] in await followOwners(workspace) }
    Task { await bundles.rewriteStale() }

    Task {
      do {
        try await workspace.reload()
      } catch {
        log.error("The applets' sessions were not scanned: \(error.localizedDescription, privacy: .public)")
      }

      for (event, folder) in early ?? [] { handleNow(event, of: folder) }

      early = nil
    }

    Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .seconds(60))
        } catch {
          return
        }

        guard let self else { return }

        let held = Set(panels.shownSessions.map(\.id)).union(triggers.runningSessions.map(\.id))

        workspace.closeIdleProcesses { held.contains($0.id) }
      }
    }
  }

  // MARK: What happens to the applets

  package func handle(_ event: DockEvent, of folder: URL) {
    if early != nil {
      early?.append((event, folder))
      return
    }

    handleNow(event, of: folder)
  }

  private func handleNow(_ event: DockEvent, of folder: URL) {
    let folder = folder.standardizedFileURL

    switch event {
    case .connected:
      triggers.connected(folder)
    case .ended:
      panels.ended(folder)
    case .activation(let active, let frame):
      panels.activated(folder, active: active, frame: frame)
    case .showPanel(let frame):
      panels.show(folder, beside: frame)
    case .fixBuild(let problem):
      sessions.fixBuild(folder, problem)
    case .approveTrigger(let path):
      triggers.approve(path, in: folder)
    case .imported(let path):
      triggers.imported(path, into: folder)
    }
  }

  // MARK: What Theseus asks

  package func make(named name: String) async throws -> ControlBundle {
    let folder = try AppletBundle.createEntry(named: name)
    let key = ArtifactRegistry.key(for: folder)
    let sources = try LocalArtifact.sourceHashes(in: folder)

    // The person made the applet, so Claude may read and drive it while its sources change only through Claude's own saves.
    guard host.decisions.edit({ $0.artifacts[key, default: .init()].vouch = sources }) else { throw ToolFailure(host.decisions.notice ?? String(localized: .appletApprovalNotSaved)) }

    host.registryChanged()
    return try await bundles.bundle(of: folder)
  }

  package func open(_ folder: URL) async throws -> ControlBundle { try await bundles.bundle(of: folder) }

  package func dock(_ folder: URL, forking transcript: URL?, settings: SessionSettings) async throws -> ControlBundle {
    let bundle = try await bundles.bundle(of: folder)

    if let transcript { Task { await panels.startDocked(folder, forking: transcript, settings: settings) } }

    return bundle
  }

  /// Adds to the draft of the conversation the applet's panel shows, and shows the panel.
  package func insertIntoPrompt(_ text: String, in folder: URL) throws {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolFailure("insertIntoPrompt(_:) takes text that is not blank.") }
    guard let conversation = panels.panel(for: folder).current, conversation.session?.agent == nil else { throw ToolFailure("The applet's Claude panel shows no conversation to add to.") }
    guard conversation.edit == nil, conversation.rewinding == nil else { throw ToolFailure("The user is editing an earlier prompt in the conversation.") }
    guard conversation.content.prompt.draft.utf8.count + text.utf8.count <= 64 << 10 else { throw ToolFailure("The applet cannot extend the draft past 64 KB.") }

    conversation.content.prompt.draft += text
    panels.show(folder)
  }

  /// A session's own Write or Edit saved `file`, so the applet the person vouched for keeps its vouch with the new sources. Changes made any
  /// other way are outside edits.
  private func vouchForWrite(of file: URL) {
    let path = LocalArtifact.canonicalFolder(file).path
    guard host.decisions.readable?.artifacts.contains(where: { $0.value.vouch != nil && path.hasPrefix($0.key + "/") }) == true else { return }

    if !host.decisions.edit({ _ = $0.vouchForWrite(of: file) }) { log.error("The vouch for \(file.path, privacy: .public) was not saved: \(self.host.decisions.notice ?? "", privacy: .public)") }
  }
}
