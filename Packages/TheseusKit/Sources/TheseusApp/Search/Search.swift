import AppKit
import ClaudeWorkspace
import CoreSpotlight
import TheseusCore
import TheseusStorage

/// Search across projects: runs the indexer whenever the sessions change and opens what a result points at.
@MainActor
public final class Search {
  let progress = SearchProgress()
  private let indexer: SearchIndexer
  private unowned let services: AppServices
  private var scheduled: Task<Void, Never>?
  private var libraryItems: [SearchNamed]?
  private var triggers: [SearchNamed]?

  init(services: AppServices) {
    self.services = services
    indexer = SearchIndexer(directory: AppPaths.support, transcriptsDirectory: services.workspace.projectsDirectory, progress: progress)
  }

  /// Indexes now, and a few seconds after the sessions or trigger files change. Changes while a pass waits join it, so a busy session elsewhere
  /// cannot hold the index back.
  public func start() {
    Task { [indexer] in await indexer.setUp { Task { @MainActor [weak self] in self?.schedule() } } }

    // A turn here moves `updatedAt` at most twice a minute, so a short turn is caught by its root process going idle. `activityState` is
    // left out, since a subagent's reads its root's whole transcript. The title is read from its stored fields, since `rowTitle` can fall
    // back to the transcript's turns, which change with every streamed message. Changes within a second join one pass.
    keepCurrent(self, coalescing: .seconds(1)) { search in
      // A session started here gets its `transcriptFile` after its first turn may already have ended.
      for session in search.services.workspace.listedProjects.flatMap(\.sessions) {
        _ = (session.updatedAt, session.appTitle, session.customTitle, session.lastPrompt, session.transcriptFile, session.children)

        if session.agent == nil { _ = session.live?.state }
      }

      search.schedule()
    }

    keepCurrent(self) { search in search.updateProjectFiles() }
  }

  private func updateProjectFiles() {
    let projects = services.workspace.listedProjects.map { services.files(in: $0.path) }.sorted {
      ($0.project.path.count, $0.project.path) > ($1.project.path.count, $1.project.path)
    }
    let libraryItems = projects.compactMap { project in project.libraryItems.map { (project.project, $0) } }
    let triggers = projects.compactMap { project in project.triggers.map { (project.project, $0) } }

    if libraryItems.count == projects.count {
      var seen: Set<String> = []
      self.libraryItems = libraryItems.flatMap { project, found in
        found.compactMap { libraryItem in
          let folder = libraryItem.folder.path
          guard seen.insert(folder).inserted else { return nil }

          return SearchNamed(target: .libraryItem(folder: folder), project: project, title: libraryItem.manifest.name, text: folder)
        }
      }
    }

    if triggers.count == projects.count {
      self.triggers = triggers.flatMap { project, found in
        found.map { trigger in
          SearchNamed(target: .trigger(file: trigger.path), project: project, title: trigger.name, text: trigger.file?.prompt ?? "")
        }
      }
    }

    schedule()
  }

  private func schedule() {
    guard scheduled == nil else { return }

    scheduled = Task(priority: .utility) { [weak self] in
      do {
        try await Task.sleep(for: .seconds(3))
      } catch {
        return
      }

      guard let self else { return }

      scheduled = nil

      for project in services.workspace.listedProjects { services.files(in: project.path).scan(stamp: project.sessions.map(\.updatedAt).max() ?? .distantPast) }

      await indexer.update(sources(), libraryItems: libraryItems, triggers: triggers)
    }
  }

  /// Every session that is not a subagent and not mid-turn, with its subagents.
  private func sources() -> [SearchSource] {
    func agents(of session: Session) -> [SearchSource.Agent] {
      session.children.filter { $0.agent != nil }.sorted { $0.id < $1.id }.flatMap { child in
        [SearchSource.Agent(id: child.id, toolUseId: child.agent?.toolUseId ?? "", title: child.rowTitle, file: child.transcriptFile)] + agents(of: child)
      }
    }

    return services.workspace.listedProjects.flatMap { project in
      project.sessions.compactMap { session in
        guard session.agent == nil, let file = session.transcriptFile, session.activityState == .idle else { return nil }

        return SearchSource(id: session.id, file: file, project: project.path, projectName: project.name, title: session.rowTitle, updatedAt: session.updatedAt, agents: agents(of: session))
      }
    }
  }

  // MARK: Opening

  /// Opens a result: a turn in its conversation, with `query` in the Find bar; a conversation; a library item in its
  /// project's Library list; a trigger in its project's Triggers list. `window` is where the search ran, which a result of its project opens in.
  func open(_ target: SearchTarget, query: String?, from window: ProjectWindowController?) {
    switch target {
    case .turn(let id, let turn, _):
      guard let session = services.workspace.session(id) else { return NSSound.beep() }

      services.windows.showConversation(session, in: window)
      services.windows.conversation(for: session)?.showFound(turn: turn, query: query)
    case .conversation(let id):
      guard let session = services.workspace.session(id) else { return NSSound.beep() }

      services.windows.showConversation(session, in: window)
    case .libraryItem(let folder):
      let folder = URL(filePath: folder)
      let project = services.workspace.projects.map(\.path.standardizedFileURL).filter { folder.path == $0.path || folder.path.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }.max { $0.path.count < $1.path.count }

      guard let project else { return NSSound.beep() }

      services.windows.showProject(at: project, preferring: window).revealLibraryItem(folder)
    case .trigger(let file):
      let project = URL(filePath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      services.windows.showProject(at: project, preferring: window).revealTrigger(file)
    }
  }

  /// A result picked in system Spotlight.
  public func open(_ activity: NSUserActivity) -> Bool {
    guard activity.activityType == CSSearchableItemActionType, let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, let target = SearchTarget(identifier: identifier) else { return false }

    open(target, query: nil, from: nil)
    return true
  }
}
