import AppKit
import CryptoKit
import Observation
import ServiceManagement
import TheseusCore
import Triggers
import UserNotifications

/// A trigger file as a project's sidebar lists it.
struct TriggerItem: Equatable {
  typealias State = TriggerState

  var path: String
  var name: String
  var file: TriggerFile?
  var state: State
  /// Newest first.
  var runs: [TriggerRun]
  var runLogError: String?
  var registryError: String?
  var next: Date?
  /// When the wait for `next` began: the last scheduled run, or the approval when no scheduled run came after it.
  var since: Date?
}

/// Theseus's side of triggers: it registers the agent, lists each project's trigger files with their state and runs, and writes the
/// registry that approves, pauses and revokes them. The agent does the running.
@MainActor @Observable
public final class Triggers {
  let store: TriggerStore
  public private(set) var registry = TriggerRegistry()
  private(set) var registryError: String?
  private(set) var agentStatus = SMAppService.Status.notRegistered
  /// Bumped when the registry or a run log changes on disk.
  private var revision = 0
  @ObservationIgnored private var cache: [String: (revision: Int, definitions: [ProjectTrigger], items: [TriggerItem])] = [:]
  @ObservationIgnored private let agent = SMAppService.agent(plistName: "net.johnsolo.Theseus.agent.plist")
  @ObservationIgnored private var registration: Task<Void, Never>?
  /// Trigger files already announced, so each new one notifies once.
  @ObservationIgnored private var noticed = Set(UserDefaults.standard.stringArray(forKey: "NoticedTriggers") ?? []) {
    didSet { UserDefaults.standard.set(Array(noticed), forKey: "NoticedTriggers") }
  }

  init(store: TriggerStore = .standard) {
    self.store = store
    reload()
  }

  /// Registers the agent, which macOS may hold for approval in Login Items, and follows the shared folder.
  public func start() {
    registration = Task { await registerAgent(again: false) }

    do {
      try FileManager.default.createDirectory(at: store.runsFolder, withIntermediateDirectories: true)
    } catch {
      log.error("Could not create the trigger runs folder \(self.store.runsFolder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    Task { [store] in
      for await _ in treeChanges(in: store.folder) { reload() }
    }

    // Login Items approval happens in System Settings, so read the status again on coming back.
    Task { [agent] in
      for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) { agentStatus = agent.status }
    }
  }

  /// Waits for the launch's registration. The agent is gone while it runs, and asking launchd to restart the agent in the middle of it
  /// leaves a job launchd can never start.
  func agentRegistered() async { await registration?.value }

  /// Registers the agent from nothing, for one launchd holds but cannot start. Ends the agent's turns.
  func registerAgentAgain() async {
    await registration?.value
    await registerAgent(again: true)
  }

  /// launchd keeps a registered agent's old plist, so after the bundled plist changes, such as gaining the applets' Mach services, the
  /// agent is unregistered before it registers again.
  private func registerAgent(again: Bool) async {
    let plist = Bundle.main.bundleURL.appending(path: "Contents/Library/LaunchAgents/net.johnsolo.Theseus.agent.plist")
    let key = "RegisteredAgentPlist"

    do {
      let hash = SHA256.hash(data: try Data(contentsOf: plist)).map { String(format: "%02x", $0) }.joined()

      if agent.status == .enabled, again || UserDefaults.standard.string(forKey: key) != hash {
        try await agent.unregister()
        log.notice("Trigger agent unregistered to register again")
      }

      try agent.register()
      UserDefaults.standard.set(hash, forKey: key)
    } catch {
      log.error("Trigger agent not registered: \(error.localizedDescription, privacy: .public)")
    }

    agentStatus = agent.status
  }

  private func reload() {
    do {
      registry = try store.readRegistry()
      registryError = nil
    } catch {
      registryError = "\(store.registryFile.path): \(error.localizedDescription)"
      log.error("Trigger registry not read: \(self.registryError ?? "", privacy: .public)")
    }
    agentStatus = agent.status
    revision += 1
  }

  func items(in project: ProjectFiles) -> [TriggerItem] {
    guard let definitions = project.triggers else { return [] }

    let key = project.project.path
    let revision = revision

    if let cached = cache[key], cached.revision == revision, cached.definitions == definitions { return cached.items }

    let items = definitions.map(item)
    cache[key] = (revision, definitions, items)
    return items
  }

  private func item(_ definition: ProjectTrigger) -> TriggerItem {
    let path = definition.path
    let runs: [TriggerRun]
    let runLogError: String?

    do {
      runs = try Array(store.readRuns(path).reversed())
      runLogError = nil
    } catch {
      log.error("Run log for \(path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      runs = []
      runLogError = error.localizedDescription
    }

    let entry = registry.triggers[path]
    let read: ProjectTrigger.Contents

    switch definition.contents {
    case .success(let contents): read = contents
    case .failure(let problem):
      return TriggerItem(path: path, name: definition.name, state: .problem(problem), runs: runs, registryError: registryError)
    }

    let state = registry.state(of: path, hash: read.hash)
    var next: Date?

    if runLogError == nil, case .schedule(let schedule) = read.file.event { next = schedule.next(after: .now) }

    let since = [entry?.approvedAt, runs.compactMap(\.scheduledFor).max()].compactMap(\.self).max()
    return TriggerItem(path: path, name: read.file.name, file: read.file, state: state, runs: runs, runLogError: runLogError, registryError: registryError, next: next, since: since)
  }

  /// Posts a notification for each readable trigger file in the project that is unapproved and not announced before. Clicking it
  /// opens the approval sheet. Files deleted from the project leave the announced list. An app's triggers show a card in its panel
  /// instead.
  func announceNew(in files: ProjectFiles) {
    guard registryError == nil, !LocalArtifacts.isInLibrary(files.project), let triggers = files.triggers else { return }

    let folder = TriggerFile.folder(in: files.project).path + "/"
    let present = Set(triggers.map(\.path))
    let gone = noticed.filter { $0.hasPrefix(folder) && !present.contains($0) }

    if !gone.isEmpty { noticed.subtract(gone) }

    let fresh = triggers.filter { $0.file != nil && registry.triggers[$0.path] == nil && !noticed.contains($0.path) }
    guard !fresh.isEmpty else { return }

    fresh.forEach { markNoticed($0.path) }

    Task {
      for trigger in fresh {
        let content = UNMutableNotificationContent()
        content.title = String(localized: .notificationTriggerNew(name: trigger.name))
        content.subtitle = files.project.lastPathComponent
        content.sound = .default
        content.userInfo = ["trigger": trigger.path, "project": files.project.path]
        await AppNotifications.post(content, what: "New trigger notification for \(trigger.path)")
      }
    }
  }

  func markNoticed(_ path: String) { noticed.insert(path) }

  /// Approves the file by the hash of its text, so an edit since then leaves it unapproved.
  func approve(_ path: String, hash: String) { change { $0.triggers[path] = TriggerRegistry.Entry(hash: hash, approvedAt: .now) } }

  func revoke(_ path: String) { change { $0.triggers[path] = nil } }

  func togglePaused(_ path: String) { change { $0.triggers[path]?.paused.toggle() } }

  public func togglePausedAll() { change { $0.pausedAll.toggle() } }

  func runNow(_ path: String) {
    do {
      try store.requestRun(path)
    } catch {
      NSAlert(error: error).runModal()
    }
  }

  private func change(_ edit: (inout TriggerRegistry) -> Void) {
    do {
      try store.updateRegistry(edit)
      reload()
    } catch {
      reload()
      NSAlert(error: error).runModal()
    }
  }
}

extension TriggerItem.State {
  var canRun: Bool { self == .approved || self == .paused || self == .pausedAll }
}
