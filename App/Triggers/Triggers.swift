import AppKit
import Observation
import ServiceManagement

/// A trigger file as a project's sidebar lists it.
struct TriggerItem: Equatable {
  enum State: Equatable {
    case unapproved, edited, approved, paused
    case problem(TriggerFile.Problem)
  }

  var path: String
  var name: String
  var file: TriggerFile?
  var state: State
  /// Newest first.
  var runs: [TriggerRun]
  var next: Date?
}

/// Theseus's side of triggers: it registers the agent, lists each project's trigger files with their state and runs, and writes the
/// registry that approves, pauses and revokes them. The agent does the running.
@MainActor @Observable
final class Triggers {
  let store: TriggerStore
  private(set) var registry: TriggerRegistry
  private(set) var agentStatus = SMAppService.Status.notRegistered
  /// Bumped whenever a trigger folder, the registry or a run log changes on disk.
  private(set) var revision = 0
  @ObservationIgnored private var watched: Set<String> = []
  @ObservationIgnored private var cache: [String: (revision: Int, items: [TriggerItem])] = [:]
  @ObservationIgnored private let agent = SMAppService.agent(plistName: "net.johnsolo.Theseus.agent.plist")

  init(store: TriggerStore = .standard) {
    self.store = store
    registry = store.readRegistry()
  }

  /// Registers the agent, which macOS may hold for approval in Login Items, and follows the shared folder.
  func start() {
    do {
      try agent.register()
    } catch {
      log.error("Trigger agent not registered: \(error.localizedDescription, privacy: .public)")
    }

    agentStatus = agent.status
    try? FileManager.default.createDirectory(at: store.runsFolder, withIntermediateDirectories: true)

    Task { [store] in
      for await _ in treeChanges(in: store.folder) { reload() }
    }
  }

  private func reload() {
    registry = store.readRegistry()
    agentStatus = agent.status
    revision += 1
  }

  /// The trigger files in `project`, which starts following its trigger folder.
  func items(in project: URL) -> [TriggerItem] {
    let key = project.standardizedFileURL.path

    if !watched.contains(key) {
      watched.insert(key)
      Task { [weak self] in
        for await _ in treeChanges(in: project, matching: TriggerFile.folder(in: project)) { self?.revision += 1 }
      }
    }

    if let cached = cache[key], cached.revision == revision { return cached.items }

    let items = TriggerFile.files(in: project).map(item)
    cache[key] = (revision, items)
    return items
  }

  private func item(_ url: URL) -> TriggerItem {
    let path = url.path
    let runs = Array(store.readRuns(path).reversed())
    let entry = registry.triggers[path]
    let read: (file: TriggerFile, hash: String)

    do {
      read = try TriggerFile.read(url)
    } catch let problem as TriggerFile.Problem {
      return TriggerItem(path: path, name: url.deletingPathExtension().lastPathComponent, state: .problem(problem), runs: runs)
    } catch {
      return TriggerItem(path: path, name: url.deletingPathExtension().lastPathComponent, state: .problem(.unreadable), runs: runs)
    }

    let state: TriggerItem.State

    if let entry {
      if entry.hash != read.hash {
        state = .edited
      } else {
        state = entry.paused || registry.pausedAll ? .paused : .approved
      }
    } else {
      state = .unapproved
    }

    var next: Date?

    if case .schedule(let schedule) = read.file.event { next = schedule.next(after: .now) }

    return TriggerItem(path: path, name: read.file.name, file: read.file, state: state, runs: runs, next: next)
  }

  /// Approves the file by the hash of its text, so an edit since then leaves it unapproved.
  func approve(_ path: String, hash: String) { change { $0.triggers[path] = TriggerRegistry.Entry(hash: hash, approvedAt: .now) } }

  func revoke(_ path: String) { change { $0.triggers[path] = nil } }

  func togglePaused(_ path: String) { change { $0.triggers[path]?.paused.toggle() } }

  func togglePausedAll() { change { $0.pausedAll.toggle() } }

  func runNow(_ path: String) {
    do {
      try store.requestRun(path)
    } catch {
      NSAlert(error: error).runModal()
    }
  }

  private func change(_ edit: (inout TriggerRegistry) -> Void) {
    var updated = store.readRegistry()
    edit(&updated)

    do {
      try store.writeRegistry(updated)
      reload()
    } catch {
      NSAlert(error: error).runModal()
    }
  }
}

extension TriggerItem.State {
  var canRun: Bool { self == .approved || self == .paused }
}

extension TriggerFile.Problem: LocalizedError {
  var errorDescription: String? {
    switch self {
    case .noFrontmatter: String(localized: .triggerProblemNoFrontmatter)
    case .unreadable: String(localized: .triggerProblemUnreadable)
    case .missingKey(let key): String(localized: .triggerProblemMissingKey(key: key))
    case .badValue(let key, let value): String(localized: .triggerProblemBadValue(key: key, value: value))
    }
  }
}
