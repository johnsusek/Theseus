import AppKit
import ExtensionFoundation
import TheseusCore

/// Builds applet folders and loads each build into a runner of the pool, one sandboxed process per applet. A runner that
/// exits without Theseus asking crashed its applet, which is turned off with a notice. It holds what the user decided (`trust`), what
/// applets ask of Theseus (`context`), Claude's changes to applets (`changes`) and the conversations that watch them (`watchers`).
@MainActor @Observable
public final class AppletRuntime {
  @ObservationIgnored private let builds: AppletBuilds
  @ObservationIgnored private let library: Library
  /// Owns the runtime, so it is held unowned.
  @ObservationIgnored private unowned let services: AppServices
  @ObservationIgnored public private(set) lazy var trust = AppletTrust(runtime: self, library: library)
  @ObservationIgnored private(set) lazy var context = ContextService(runtime: self)
  @ObservationIgnored private(set) lazy var changes = AppletChanges(runtime: self)
  @ObservationIgnored private(set) lazy var watchers = AppletWatches(runtime: self, services: services)
  /// What runners send, filed by their slot.
  @ObservationIgnored private lazy var hostCalls = RunnerHostCalls(
    log: { [weak self] slot, line in self?.logged(slot, line) },
    write: { [weak self] slot, name, data, expected in await self?.write(slot, name, data, expected) ?? (nil, "Theseus is quitting.") },
    keepDrafts: { [weak self] slot, drafts in self?.keepDrafts(slot, drafts) },
    request: { [weak self] slot, window, request in
      guard let self else { throw ToolFailure("Theseus is quitting.") }

      return try await answer(slot: slot, windowId: window, request: request)
    },
    exited: { [weak self] slot in self?.runnerExited(slot) }
  )
  @ObservationIgnored private(set) lazy var pool = RunnerPool(calls: hostCalls)
  @ObservationIgnored private var stores: [String: AppletDataStore] = [:]
  @ObservationIgnored private var watches: [String: Task<Void, Never>] = [:]
  /// Every applet met in this launch, by folder path; only those that are on build.
  @ObservationIgnored private var loadedApplets: [String: LoadedApplet] = [:]
  /// The open project windows.
  @ObservationIgnored private var windows: [ProjectWindowController] = []
  @ObservationIgnored private var quitting = false
  @ObservationIgnored private let launchedExecutable = AppletRuntime.executableStamp()
  /// The executable each applet was last restarted for, by folder, so a runner that keeps exiting after a replacement counts as a crash.
  @ObservationIgnored private var restartedAfterReplacement: [String: String] = [:]
  /// Each applet's unsaved edits as its runner last reported them, by folder, handed to its next process. The runner reports at
  /// most every 200 ms, so parking, eviction or a crash loses only the edits of that last moment.
  @ObservationIgnored private var drafts: [String: Data] = [:]
  /// Folders turned off for a crash whose notice no window has shown yet.
  @ObservationIgnored private var unnoticed: [String] = []
  /// Changes with any applet's state, build or windows, so the lists that show applets follow.
  private(set) var revision = 0

  init(services: AppServices) {
    let bundle = Bundle.main.bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
    let sdk = AppletSDK(modules: bundle.appending(path: "Resources/AppletSDK", directoryHint: .isDirectory), frameworks: bundle.appending(path: "Frameworks", directoryHint: .isDirectory))

    self.services = services
    library = services.library
    builds = AppletBuilds(sdk: sdk, directory: PoolRunner.buildCache, moduleCache: AppletBuilds.moduleCache)
  }

  /// The runner identity an applet's tab shows a scene of, known once its runner has started.
  func identity(of folder: URL) -> AppExtensionIdentity? { pool.identity(of: folder) }

  /// The runner that runs the applet now.
  func runner(for folder: URL) throws -> PoolRunner {
    guard let runner = pool.runner(of: folder) else { throw ToolFailure("The applet is not running.") }

    return runner
  }

  /// The address of an applet's Viewer tab. The first tab is named by an empty mount, which is how the Library list opens it, so
  /// the applet opening it by id lands in the same tab.
  func address(of folder: URL, mount: String) -> MountAddress {
    let first = loadedApplets[LibraryRegistry.key(for: folder)]?.contents?.tabs.first?.id
    return MountAddress(applet: Library.Item.id(for: folder), mount: mount == first ? "" : mount)
  }

  /// The folder an address names, nil when no applet Theseus knows has its id.
  func folder(for address: MountAddress) -> URL? { loadedApplets.values.first { $0.id == address.applet }?.folder ?? library.folder(id: address.applet) }

  static func isInScope(_ folder: URL, project: URL) -> Bool { Library.Item.isAppletFolder(folder, in: project) }

  func isInProject(_ folder: URL) -> Bool { projects.contains { Self.isInScope(folder, project: $0) } }

  func loadedApplet(at path: String) -> LoadedApplet? { loadedApplets[path] }

  /// The manifest's name, or the folder's when the manifest does not read.
  func name(of folder: URL) -> String {
    do {
      return try Library.Item.read(folder).manifest.name
    } catch {
      log.error("Applet manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return folder.lastPathComponent
    }
  }

  // MARK: Loading

  /// The applet in `folder`, registered so its addresses find it again.
  func load(_ folder: URL) -> LoadedApplet {
    let folder = Library.Item.canonicalFolder(folder)

    if let loaded = loadedApplets[folder.path] { return loaded }

    do {
      _ = try library.register(folder)
    } catch {
      log.error("Applet \(folder.path, privacy: .public) not registered: \(error.localizedDescription, privacy: .public)")
    }

    let loaded = LoadedApplet(build: builds.build(for: folder), name: name(of: folder))

    loadedApplets[folder.path] = loaded
    return loaded
  }

  private func monitor(_ loaded: LoadedApplet) {
    let folder = loaded.folder
    let path = folder.path
    let approval = trust.approval(of: folder)
    guard loaded.inUse, approval == .on || approval == .unapproved else { return }

    if watches[path] == nil {
      watches[path] = Task { [weak self] in
        for await change in treeFileChanges(in: folder.deletingLastPathComponent(), matching: folder) {
          guard !Task.isCancelled else { return }

          await self?.folderChanged(path, change)
          if case .unavailable = change { break }
        }

        guard !Task.isCancelled else { return }

        await self?.watchFailed(path)
      }
    }

    guard approval == .on, stores[path] == nil else { return }

    stores[path] = AppletDataStore(folder: folder)
    loaded.build.authorized = { [weak self] hashes in
      self?.trust.permits(hashes, in: folder) == true
    }
    loaded.build.observe(self) { [weak self, weak loaded] in
      guard let self, let loaded else { return }

      buildChanged(loaded)
    }
    Task { await loaded.build.current() }
    buildChanged(loaded)
  }

  /// macOS refused or dropped the folder's watch, so the registration is cleared and retried while the applet is in use.
  private func watchFailed(_ path: String) async {
    watches[path] = nil
    loadedApplets[path]?.print(String(localized: .appletWatchFailed))

    do {
      try await Task.sleep(for: .seconds(5))
    } catch {
      return
    }

    guard watches[path] == nil, let loaded = loadedApplets[path] else { return }

    monitor(loaded)
  }

  /// Gives the applet a runner and loads its newest build there, as when a tab showing it comes on screen.
  func wake(_ loaded: LoadedApplet) {
    guard loaded.inUse, trust.mayServe(loaded.folder) else { return }

    monitor(loaded)
    loaded.lastShown = .now
    guard loaded.parked else { return }

    loaded.parked = false
    loaded.capacityLimited = false
    buildChanged(loaded)
  }

  /// A tab began showing the applet.
  func attach(_ loaded: LoadedApplet) {
    loaded.pages += 1
    loaded.idleTask?.cancel()
    loaded.idleTask = nil
    monitor(loaded)
  }

  /// A tab stopped showing the applet.
  func detach(_ loaded: LoadedApplet) {
    loaded.pages -= 1
    if loaded.pages == 0 { trust.setLive(false, for: loaded.folder) }

    parkWhenIdle(loaded)
  }

  private func parkWhenIdle(_ loaded: LoadedApplet) {
    guard !loaded.inUse, loaded.idleTask == nil else { return }

    loaded.idleTask = Task { [weak self, weak loaded] in
      do {
        try await Task.sleep(for: .seconds(3))
      } catch {
        return
      }

      guard let self, let loaded else { return }

      loaded.idleTask = nil
      if !loaded.inUse { stop(loaded.folder.path) }
    }
  }

  /// Ends the applet's process; its builds wait until something shows it again.
  private func park(_ loaded: LoadedApplet) {
    pool.release(loaded.folder)
    loaded.capacityLimited = false
    loaded.parked = true
    loaded.runnerExited()
    loaded.announce()
    revision += 1
  }

  func requireCurrent(_ loaded: LoadedApplet, generation: Int) throws {
    guard loadedApplets[loaded.folder.path] === loaded,
          loaded.build.isCurrent, case .built(_, let newest) = loaded.build.result, newest == generation,
          loaded.generation == generation, loaded.failure == nil, loaded.contents != nil,
          let hashes = loaded.loadedHashes, hashes == loaded.build.sourceHashes, trust.permits(hashes, in: loaded.folder) else {
      throw ToolFailure("The applet changed or stopped.")
    }
  }

  func requireVouchedBuild(_ loaded: LoadedApplet) throws {
    guard loadedApplets[loaded.folder.path] === loaded, loaded.build.isCurrent, let hashes = loaded.build.sourceHashes,
          trust.permits(hashes, in: loaded.folder), trust.vouchedHashes(loaded.folder) == hashes else {
      throw ToolFailure("Claude's page tools are unavailable for applet \(loaded.id).")
    }
  }

  func withSettled<Result>(_ loaded: LoadedApplet, evenIfHeld: Bool = false, forClaude: Bool = false, work: ([CompilerDiagnostic]) async throws -> Result) async throws -> Result {
    try trust.requireActive(loaded)
    loaded.toolUses += 1
    loaded.idleTask?.cancel()
    loaded.idleTask = nil
    defer {
      loaded.toolUses -= 1
      parkWhenIdle(loaded)
    }

    wake(loaded)
    do {
      let errors = try await loaded.settle(evenIfHeld: evenIfHeld) {
        try self.trust.requireActive(loaded)
        guard !loaded.capacityLimited else { throw ToolFailure("All applet runners are in use.") }
      }

      if forClaude { try requireVouchedBuild(loaded) }

      return try await loaded.withBuildResult(errors, forClaude: forClaude, work: work)
    } catch {
      // Compiler output and runner failures can contain source text or applet data.
      if forClaude, loaded.build.result != .toolsMissing { try requireVouchedBuild(loaded) }

      throw error
    }
  }

  /// Retire the old process before a new source set can supply actions or console messages.
  private func buildChanged(_ loaded: LoadedApplet) {
    guard trust.mayServe(loaded.folder) else {
      if stores[loaded.folder.path] != nil { stopBuilding(loaded) }

      return
    }

    if let running = loaded.loadedHashes, running != trust.runHashes(loaded.folder) {
      drafts[loaded.folder.path] = nil
      pool.release(loaded.folder)
      loaded.runnerExited()
    }

    // A build that is running or whose sources are unchecked since a cold start waits, so stale code never loads into a fresh runner.
    if !loaded.parked, !quitting, loaded.build.isCurrent, case .built(let dylib, let generation) = loaded.build.result,
       generation > loaded.requested, let lease = loaded.build.retain(dylib) {
      loaded.requested = generation
      Task {
        defer { lease() }
        await send(loaded, dylib: dylib, generation: generation)
      }
    }

    loaded.announce()
    revision += 1
  }

  private func send(_ loaded: LoadedApplet, dylib: URL, generation: Int) async {
    func authorized() -> Bool {
      guard loaded.build.isCurrent, case .built(_, let newest) = loaded.build.result, newest == generation, loaded.requested == generation,
            let hashes = loaded.build.sourceHashes, !loaded.parked else { return false }

      return trust.permits(hashes, in: loaded.folder)
    }

    guard authorized() else {
      if loaded.requested == generation { loaded.requested = loaded.generation }

      return
    }

    let path = loaded.folder.path
    let started = ContinuousClock.now

    let claim = pool.claim(loaded.folder) { [loadedApplets] folders in
      folders.filter { folder in
        guard let other = loadedApplets[folder.path] else { return true }

        return other.visiblePages.isEmpty && other.toolUses == 0
      }.min { (loadedApplets[$0.path]?.lastShown ?? .distantPast) < (loadedApplets[$1.path]?.lastShown ?? .distantPast) }
    }

    guard let (runner, evicted) = claim else {
      if pool.allFailed {
        loaded.failedToLoad(generation: generation, reason: String(localized: .appletRunnersFailed))
        loaded.announce()
        revision += 1
        return
      }

      loaded.parked = true
      loaded.capacityLimited = true
      loaded.requested = loaded.generation
      loaded.announce()
      revision += 1
      return
    }

    if let evicted, let other = loadedApplets[evicted.path] {
      log.info("Applet \(other.id, privacy: .public) gave up its runner to \(loaded.id, privacy: .public)")
      other.parked = true
      other.capacityLimited = true
      other.runnerExited()
      other.announce()
    }

    do {
      let capabilities = trust.grants(of: loaded.folder).capabilities
      let contents = try await runner.load(folder: loaded.folder, dylib: dylib, symbol: AppletSources.entrySymbol, generation: generation, capabilities: capabilities, drafts: drafts[path]) {
        guard pool.runner(of: loaded.folder) === runner, authorized(),
              let store = stores[path] else { throw CancellationError() }

        let files = try await store.files()
        guard stores[path] === store, authorized() else { throw CancellationError() }

        return files
      }

      guard pool.runner(of: loaded.folder) === runner else { return }

      guard authorized() else {
        if loaded.requested == generation { park(loaded) }

        return
      }

      if generation > loaded.generation {
        loaded.loaded(contents, generation: generation, name: name(of: loaded.folder))
        log.info("Applet \(loaded.id, privacy: .public) build \(generation) loaded in runner \(runner.slot) in \(started.duration(to: .now), privacy: .public)")
        trust.record(loaded)
      }
    } catch let failure as RunnerLaunchFailure {
      // The slot is at fault, not the applet, so the applet moves to the next slot. A newer build's send makes that move itself.
      log.error("Runner \(runner.slot) did not start and is left out until Theseus quits: \(failure.reason, privacy: .public)")
      pool.failedToStart(runner.slot)
      if loaded.requested == generation { await send(loaded, dylib: dylib, generation: generation) }
      return
    } catch {
      if error is CancellationError, loaded.requested == generation {
        loaded.requested = loaded.generation
        buildChanged(loaded)
      } else if loaded.requested == generation {
        loaded.build.reject(dylib)
        loaded.failedToLoad(generation: generation, reason: error.localizedDescription)
      }
    }

    loaded.announce()
    revision += 1
  }

  // MARK: What runners send

  /// A line the slot's applet logged, cut to 2,000 characters, and at most 50 lines a second.
  private func logged(_ slot: Int, _ line: String) {
    guard let folder = pool.folder(in: slot), let loaded = loadedApplets[folder.path] else { return }

    let second = Int(Date.now.timeIntervalSince1970)

    if loaded.logBudget.second != second { loaded.logBudget = (second, 0) }

    loaded.logBudget.count += 1

    if loaded.logBudget.count == 51 { loaded.print("(More than 50 lines in a second; the rest of this second's lines were dropped.)") }

    guard loaded.logBudget.count <= 50 else { return }

    loaded.print(String(line.prefix(2000)))
  }

  /// Writes a data file the slot's applet set, or with nil data removes a record.
  private func write(_ slot: Int, _ name: String, _ data: Data?, _ expected: Data?) async -> (Data?, String?) {
    guard let folder = pool.folder(in: slot), let store = stores[folder.path], let loaded = loadedApplets[folder.path],
          trust.mayServe(folder) else { return (nil, "This applet is stopped.") }

    do {
      let (change, failure) = try await store.write(name, data: data, expected: expected)

      if failure == nil, data != expected { watchers.mark(name, in: folder) }

      guard stores[folder.path] === store, pool.folder(in: slot) == folder else { return (nil, "This applet is stopped.") }

      if let failure { loaded.print(failure) }

      return (change, failure)
    } catch {
      return (nil, error.localizedDescription)
    }
  }

  private func keepDrafts(_ slot: Int, _ drafts: Data) {
    guard let folder = pool.folder(in: slot) else { return }

    self.drafts[folder.path] = drafts.isEmpty ? nil : drafts
  }

  /// Replaces data files as one change, in turn with the runner's writes when the applet has a store.
  func saveBatch(_ changes: [String: Data?], replacing expected: [String: Data?], in folder: URL) async throws {
    guard let store = stores[folder.path] else { return try ArtifactRoutes.saveBatch(changes, replacing: expected, in: folder) }

    try await store.writeBatch(changes, replacing: expected)
  }

  private func answer(slot: Int, windowId: String, request: Data) async throws -> Data {
    guard let folder = pool.folder(in: slot) else { throw ToolFailure("The applet is not running.") }

    return try await context.answer(folder: folder.path, windowId: windowId, request: request)
  }

  // MARK: Applet data

  /// The same watch handles approval, source builds and data for each visible or tool-used applet.
  private func folderChanged(_ path: String, _ change: TreeFileChange) async {
    guard let loaded = loadedApplets[path] else { return }
    guard trust.mayServe(loaded.folder) else {
      if stores[path] != nil {
        stopBuilding(loaded)
      } else {
        loaded.announce()
      }

      return
    }

    if stores[path] == nil {
      monitor(loaded)
      return
    }

    let names: Set<String>?

    switch change {
    case .paths(let files, let subtrees):
      let changed = files.union(subtrees)
      let prefix = ArtifactRoutes.dataFolderName + "/"

      // A change to `data` itself lists the folder again. Otherwise only the data files and records named change, and a collection
      // folder made, moved or removed is listed again.
      names = changed.contains(ArtifactRoutes.dataFolderName) ? nil : Set(changed.compactMap { path in
        guard path.hasPrefix(prefix), path.dropFirst(prefix.count).split(separator: "/").count <= 2 else { return nil }

        return String(path.dropFirst(prefix.count))
      })
      if !subtrees.isEmpty || files.contains(where: { $0.hasSuffix(".swift") }) { Task { await loaded.build.current() } }
    case .watching, .rescan, .unavailable:
      names = nil
      Task { await loaded.build.current() }
    }

    guard names?.isEmpty != true, let runner = pool.runner(of: loaded.folder), let store = stores[path] else { return }

    do {
      if let changes = try await store.changes(names: names), stores[path] === store, pool.runner(of: loaded.folder) === runner {
        runner.setFileChanges(folder: loaded.folder, changes: changes)
      }
    } catch is CancellationError {
      return
    } catch {
      loaded.print(error.localizedDescription)
    }
  }

  // MARK: Windows

  func registerWindow(_ window: ProjectWindowController) {
    if !windows.contains(where: { $0 === window }) {
      windows.append(window)
      revision += 1
    }
  }

  func windowBecameMain(_ window: ProjectWindowController) { showNotice(in: window) }

  func closeWindow(_ window: ProjectWindowController) {
    windows.removeAll { $0 === window }
    context.forgetWindow(window)

    for (path, loaded) in loadedApplets where !isInProject(loaded.folder) { stop(path) }

    revision += 1
  }

  /// The projects of the open windows, each once.
  var projects: [URL] {
    _ = revision
    var seen = Set<String>()

    return windows.map(\.project).filter { seen.insert($0.standardizedFileURL.path).inserted }
  }

  /// The applets each project has loaded, as the Projects window's Library list shows them.
  func entries(in projects: [URL]) -> [AppletEntry] {
    _ = revision
    var seen = Set<String>()

    return projects.flatMap { trust.recorded(in: $0) }.compactMap { folder in
      let folder = Library.Item.canonicalFolder(folder)
      // An applet is listed before it has any Swift files.
      guard seen.insert(folder.path).inserted, Library.Item.isApplet(folder) else { return nil }

      return AppletEntry(folder: folder, name: name(of: folder), state: state(of: folder))
    }
  }

  private func state(of folder: URL) -> AppletEntry.State {
    switch trust.approval(of: folder) {
    case .unapproved: return .unapproved
    case .off: return .off
    case .crashed: return .crashed
    case .on: break
    }

    guard let loaded = loadedApplets[folder.path] else { return .idle }

    switch loaded.build.result {
    case .failed, .unavailable, .toolsMissing:
      return .buildFailed
    case .built(_, let generation):
      if loaded.failure?.generation == generation { return .buildFailed }
    case nil:
      break
    }

    if loaded.parked { return .idle }

    return loaded.contents == nil ? .building : .running
  }

  // MARK: On and off

  func start(_ folder: URL) {
    let loaded = load(folder)

    if stores[loaded.folder.path] != nil, loaded.build.sourceHashes != trust.runHashes(loaded.folder) {
      stopBuilding(loaded)
    }

    loaded.name = name(of: loaded.folder)

    if loaded.visiblePages.isEmpty {
      monitor(loaded)
    } else {
      wake(loaded)
    }

    loaded.announce()
    revision += 1
  }

  /// Stops a library entry that was moved to the Trash and forgets its approval, data and drafts.
  func forgetApplet(_ folder: URL) {
    let path = LibraryRegistry.key(for: folder)

    stop(path)
    loadedApplets[path] = nil
    changes.forget(path)
    watchers.forget(path)
    drafts[path] = nil
    library.forget(folder)
    trust.forgetEntry(at: path)
    revision += 1
  }

  /// Stops the applet's builds, closes its watcher and ends its process.
  func stop(_ path: String) {
    watches.removeValue(forKey: path)?.cancel()

    if let loaded = loadedApplets[path] {
      if !loaded.inUse { trust.setLive(false, for: loaded.folder) }

      loaded.idleTask?.cancel()
      loaded.idleTask = nil
      stopBuilding(loaded)
    }

    revision += 1
  }

  private func stopBuilding(_ loaded: LoadedApplet) {
    drafts[loaded.folder.path] = nil
    stores.removeValue(forKey: loaded.folder.path)?.stop()
    loaded.build.stopObserving(self)
    park(loaded)
  }

  /// Runs a registry edit, then starts or stops each applet met in this launch whose approval the edit changed.
  func followApprovals(_ edit: () -> Bool) -> Bool {
    let prior = loadedApplets.mapValues { trust.approval(of: $0.folder) }
    let saved = edit()

    for (path, loaded) in loadedApplets where prior[path] != trust.approval(of: loaded.folder) {
      if trust.mayServe(loaded.folder) {
        start(loaded.folder)
      } else {
        stop(path)
        monitor(loaded)
      }
    }

    revision += 1
    return saved
  }

  // MARK: Crashes

  /// The applet's executable as it is on disk now: its file number and modification time, or nothing while it is being replaced.
  private static func executableStamp() -> String {
    guard let path = Bundle.main.executablePath else { return "" }

    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      return "\(attributes[.systemFileNumber] as? Int ?? 0) \((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    } catch {
      return ""
    }
  }

  /// A runner holds one applet, so the one it held crashed, whatever it was doing. An install or update that replaces the applet on
  /// disk makes the system end its runners, so an applet's first exit after each replacement is no crash and it starts again.
  private func runnerExited(_ slot: Int) {
    guard let folder = pool.folder(in: slot) else { return }

    pool.exited(slot)
    guard !quitting, let loaded = loadedApplets[folder.path] else { return }

    let stamp = Self.executableStamp()

    if stamp != launchedExecutable, restartedAfterReplacement[folder.path] != stamp {
      log.notice("Applet \(loaded.id, privacy: .public) lost runner \(slot) when Theseus was replaced on disk")
      restartedAfterReplacement[folder.path] = stamp
      loaded.runnerExited()
      loaded.parked = true
      loaded.announce()
      revision += 1
      wake(loaded)
      return
    }

    log.error("Applet \(loaded.id, privacy: .public) crashed runner \(slot)")
    loaded.runnerExited()
    loaded.parked = true
    markCrashed(folder.path)
  }

  private func markCrashed(_ path: String) {
    trust.recordCrash(at: path)
    stop(path)

    if !unnoticed.contains(path) { unnoticed.append(path) }

    for window in windows { showNotice(in: window) }
  }

  /// Shows the first unshown crash notice for an applet in the window's scope, then the next once it closes.
  private func showNotice(in window: ProjectWindowController) {
    guard let path = unnoticed.first(where: { Self.isInScope(URL(filePath: $0), project: window.project) }), let sheetWindow = window.window else { return }

    let folder = URL(filePath: path, directoryHint: .isDirectory)
    let alert = NSAlert()

    unnoticed.removeAll { $0 == path }
    alert.messageText = String(localized: .appletCrashedNotice(name: name(of: folder)))
    if let notice = trust.registryNotice { alert.informativeText = notice }

    alert.addButton(withTitle: String(localized: .commonOk))
    alert.addButton(withTitle: String(localized: .appletTurnOn))
    alert.beginSheetModal(for: sheetWindow) { [weak self, weak window] response in
      guard let self else { return }

      if response == .alertSecondButtonReturn { trust.setEnabled(true, folder, window: window?.window) }

      if let window { showNotice(in: window) }
    }
  }

  /// Theseus is quitting, which ends the runners too, and that is no crash.
  func quit() { quitting = true }
}

/// An applet as the Projects window's Library list shows it.
struct AppletEntry: Identifiable {
  enum State {
    case unapproved, off, crashed, building, buildFailed, running, idle

    var title: String {
      switch self {
      case .unapproved: String(localized: .appletStateUnapproved)
      case .off: String(localized: .appletStateOff)
      case .crashed: String(localized: .appletStateCrashed)
      case .building: String(localized: .appletStateBuilding)
      case .buildFailed: String(localized: .appletBuildFailed)
      case .running: String(localized: .appletStateRunning)
      case .idle: String(localized: .appletStateIdle)
      }
    }
  }

  let folder: URL
  let name: String
  let state: State

  var id: String { folder.path }
  /// Whether its On checkbox is checked.
  var isOn: Bool { ![.off, .crashed, .unapproved].contains(state) }
}
