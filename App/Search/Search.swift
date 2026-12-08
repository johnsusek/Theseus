import AppKit
import ClaudeWorkspace
import CoreSpotlight

/// Search across projects: runs the indexer whenever the sessions change and opens what a result points at.
@MainActor
final class Search {
  let progress = SearchProgress()
  private let indexer: SearchIndexer
  private unowned let app: AppDelegate
  private var scheduled: Task<Void, Never>?
  /// The artifacts the next pass indexes; nil keeps what the last pass indexed.
  private var artifacts: [SearchNamed]?
  /// The first pass looks for artifacts itself; later ones take what the Artifacts window finds.
  private var findsArtifacts = true

  init(app: AppDelegate) {
    self.app = app
    indexer = SearchIndexer(directory: app.workspace.recordsURL.deletingLastPathComponent(), progress: progress)
  }

  /// Indexes now, and a few seconds after the sessions or trigger files change. Changes while a pass waits join it, so a busy session elsewhere
  /// cannot hold the index back.
  func start() {
    Task { [indexer] in await indexer.setUp { Task { @MainActor [weak self] in self?.schedule() } } }

    keepCurrent(self) { search in
      for session in search.app.workspace.projects.flatMap(\.sessions) { _ = (session.updatedAt, SidebarStatus(session), session.title) }

      _ = search.app.triggers.revision

      search.schedule()
    }
  }

  /// The Artifacts window found these, so the index follows them.
  func found(_ artifacts: [LocalArtifact]) {
    self.artifacts = named(artifacts)
    schedule()
  }

  private func schedule() {
    guard scheduled == nil else { return }

    scheduled = Task(priority: .utility) { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      guard let self else { return }

      scheduled = nil
      let projects = app.workspace.projects.filter { !$0.isScratch }.map(\.path)
      let sources = sources()

      if findsArtifacts {
        findsArtifacts = false
        artifacts = named(await Task.detached { findArtifacts(in: projects) }.value)
      }

      let triggers = await Task.detached { Self.triggers(in: projects) }.value
      let artifacts = artifacts
      self.artifacts = nil
      await indexer.update(sources, artifacts: artifacts, triggers: triggers)
    }
  }

  /// Every session that is not a subagent and not mid-turn, with its subagents.
  private func sources() -> [SearchSource] {
    func agents(of session: Session) -> [SearchSource.Agent] {
      session.children.filter { $0.agent != nil }.sorted { $0.id < $1.id }.flatMap { child in
        [SearchSource.Agent(id: child.id, toolUseId: child.agent?.toolUseId ?? "", title: child.rowTitle, file: child.transcriptFile)] + agents(of: child)
      }
    }

    return app.workspace.projects.flatMap { project in
      project.sessions.compactMap { session in
        guard session.agent == nil, let file = session.transcriptFile, ![.working, .waiting].contains(SidebarStatus(session)) else { return nil }

        return SearchSource(id: session.id, file: file, project: project.path, projectName: projectTitle(project.path, scratch: app.workspace.scratchDirectory), title: session.rowTitle, updatedAt: session.updatedAt, agents: agents(of: session))
      }
    }
  }

  /// Each artifact under the project that holds it.
  private func named(_ artifacts: [LocalArtifact]) -> [SearchNamed] {
    let projects = app.workspace.projects.map(\.path.standardizedFileURL)

    return artifacts.map { artifact in
      let folder = artifact.folder.standardizedFileURL
      let project = projects.filter { folder.path.hasPrefix($0.path) }.max { $0.path.count < $1.path.count } ?? folder
      return SearchNamed(target: .artifact(folder: folder.path), project: project, title: artifact.manifest.name, text: folder.path)
    }
  }

  /// Each project's trigger files by name and prompt; one that does not read is listed by its file name, as the Triggers list does.
  private nonisolated static func triggers(in projects: [URL]) -> [SearchNamed] {
    projects.flatMap { project in
      TriggerFile.files(in: project).map { url in
        let file = try? TriggerFile.read(url).file
        return SearchNamed(target: .trigger(file: url.path), project: project, title: file?.name ?? url.deletingPathExtension().lastPathComponent, text: file?.prompt ?? "")
      }
    }
  }

  // MARK: Opening

  /// Opens a result: a turn in its conversation, with `query` in the Find bar; a file in its project's Viewer; an artifact in the
  /// Artifacts window; a trigger in its project's Triggers list. `window` is where the search ran, which a result of its project opens in.
  func open(_ target: SearchTarget, query: String?, from window: ProjectWindowController?) {
    switch target {
    case .turn(let id, let turn, _):
      guard let session = app.workspace.session(id) else { return NSSound.beep() }

      let project = (session.agentRoot?.project?.path ?? session.workingDirectory).standardizedFileURL.path
      app.showConversation(session, in: window?.project.path == project ? window : nil)
      app.conversation(for: session)?.showFound(turn: turn, query: query)
    case .file(let path):
      guard let project = app.workspace.projects.map(\.path).filter({ path.hasPrefix($0.standardizedFileURL.path + "/") }).max(by: { $0.path.count < $1.path.count }) else { return NSSound.beep() }

      let host = window?.project.path == project.standardizedFileURL.path ? window : nil
      let shown = host ?? app.projectWindow(for: project)
      shown.current?.showInViewer(.file(URL(filePath: path)))
      shown.window?.makeKeyAndOrderFront(nil)
    case .artifact(let folder):
      ArtifactsWindowController.shared.showArtifact(at: folder)
    case .trigger(let file):
      let project = URL(filePath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      let host = window?.project.path == project.standardizedFileURL.path ? window : nil
      let shown = host ?? app.projectWindow(for: project)
      shown.window?.makeKeyAndOrderFront(nil)
      shown.revealTrigger(file)
    }
  }

  /// A result picked in system Spotlight.
  func open(_ activity: NSUserActivity) -> Bool {
    guard activity.activityType == CSSearchableItemActionType, let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, let target = SearchTarget(identifier: identifier) else { return false }

    open(target, query: nil, from: nil)
    return true
  }
}
