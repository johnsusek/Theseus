import AppKit
import ExtensionFoundation
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// Builds native artifact folders and loads each build into a runner of the pool, one sandboxed process per artifact. A runner that
/// exits without Theseus asking crashed its artifact, which is turned off with a notice.
@MainActor @Observable
final class ExtensionLoader {
  @ObservationIgnored private let builds: ExtensionBuilds
  @ObservationIgnored private let localArtifacts: LocalArtifacts
  @ObservationIgnored private let decisions = ExtensionDecisions(store: ExtensionStore(folder: LocalArtifacts.library))
  /// What runners and app processes send, filed by their slot.
  @ObservationIgnored private(set) lazy var hostCalls = RunnerHostCalls(
    log: { [weak self] slot, line in self?.logged(slot, line) },
    write: { [weak self] slot, name, data, expected in await self?.write(slot, name, data, expected) ?? (nil, "Theseus is quitting.") },
    keepDrafts: { [weak self] slot, drafts in self?.keepDrafts(slot, drafts) },
    request: { [weak self] slot, window, request in
      guard let self else { throw ToolFailure("Theseus is quitting.") }

      return try await answer(slot: slot, windowId: window, request: request)
    },
    connected: { [weak self] slot in self?.resendWindows(slot: slot) },
    exited: { [weak self] slot in self?.runnerExited(slot) }
  )
  @ObservationIgnored private(set) lazy var pool = RunnerPool(calls: hostCalls)
  /// The apps whose own processes are connected, by folder path.
  @ObservationIgnored private var apps: [String: ProcessRunner] = [:]
  @ObservationIgnored private var stores: [String: ArtifactDataStore] = [:]
  @ObservationIgnored private var watches: [String: Task<Void, Never>] = [:]
  /// The windows whose state the runners mirror for artifacts' contexts.
  @ObservationIgnored var mirrors: [ExtensionWindowMirror] = []
  /// Every artifact met in this launch, by folder path; only those that are on build.
  @ObservationIgnored private var extensions: [String: LoadedExtension] = [:]
  /// The open project windows.
  @ObservationIgnored private var windows: [ProjectWindowController] = []
  @ObservationIgnored private var quitting = false
  @ObservationIgnored private let launchedExecutable = ExtensionLoader.executableStamp()
  /// The executable each artifact was last restarted for, by folder, so a runner that keeps exiting after a replacement counts as a crash.
  @ObservationIgnored private var restartedAfterReplacement: [String: String] = [:]
  /// Each app's fetches, by folder, made again when its approved hosts change.
  @ObservationIgnored private var fetchers: [String: (hosts: [String], fetcher: AppFetcher)] = [:]
  @ObservationIgnored let asks = AppAsk()
  /// Each app's last `send_to_app`, by folder: the data files it replaced (nil for one it created) and what it wrote, for one undo.
  @ObservationIgnored var sends: [String: (old: [String: Data?], new: [String: Data?])] = [:]
  /// Each artifact's unsaved edits as its runner last reported them, by folder, handed to its next process. The runner reports at
  /// most every 200 ms, so parking, eviction or a crash loses only the edits of that last moment.
  @ObservationIgnored private var drafts: [String: Data] = [:]
  @ObservationIgnored var conversationBudgets: [String: ExtensionConversationBudget] = [:]
  /// Folders turned off for a crash whose notice no window has shown yet.
  @ObservationIgnored private var unnoticed: [String] = []
  /// Changes with any artifact's state, build or windows, so the lists that show artifacts follow.
  private(set) var revision = 0

  init(localArtifacts: LocalArtifacts) {
    let bundle = Bundle.main.bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
    let sdk = ExtensionSDK(modules: bundle.appending(path: "Resources/ExtensionSDK", directoryHint: .isDirectory), frameworks: bundle.appending(path: "Frameworks", directoryHint: .isDirectory))

    self.localArtifacts = localArtifacts
    builds = ExtensionBuilds(sdk: sdk, directory: ExtensionRunner.buildCache, moduleCache: ExtensionRunner.moduleCache)

    if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }
  }

  /// The runner identity an artifact's tab or list shows a scene of, known once its runner has started.
  func identity(of folder: URL) -> AppExtensionIdentity? { pool.identity(of: folder) }

  /// The runner that runs the artifact now.
  func runner(for folder: URL) throws -> any ArtifactRunner {
    guard let runner = runner(of: folder) else { throw ToolFailure("The artifact is not running.") }

    return runner
  }

  /// An app's own process, or the pool's runner that holds the artifact.
  private func runner(of folder: URL) -> (any ArtifactRunner)? { apps[ExtensionRegistry.key(for: folder)] ?? pool.runner(of: folder) }

  /// The folder of the runner or app process that files its messages under `slot`.
  private func folder(in slot: Int) -> URL? { pool.folder(in: slot) ?? apps.values.first { $0.slot == slot }?.folder }

  /// The address of an artifact's Viewer tab. The first tab is named by an empty mount, which is how the Artifacts list opens it, so
  /// the artifact opening it by id lands in the same tab.
  func address(of folder: URL, mount: String) -> MountAddress {
    let first = extensions[ExtensionRegistry.key(for: folder)]?.contents?.tabs.first?.id
    return MountAddress(artifact: LocalArtifact.id(for: folder), mount: mount == first ? "" : mount)
  }

  func address(of folder: URL, list: String) -> MountAddress { MountAddress(artifact: LocalArtifact.id(for: folder), mount: list) }

  /// The folder an address names, nil when no artifact Theseus knows has its id.
  func folder(for address: MountAddress) -> URL? { extensions.values.first { $0.id == address.artifact }?.folder ?? localArtifacts.folder(id: address.artifact) }

  /// Whether a project window shows the artifact in `folder`: one inside the project, or one in the library.
  static func isInScope(_ folder: URL, project: URL) -> Bool {
    let folderPath = LocalArtifact.canonicalFolder(folder).path
    let projectPath = LocalArtifact.canonicalFolder(project).path
    let descendantPrefix = projectPath.hasSuffix("/") ? projectPath : projectPath + "/"
    return LocalArtifacts.isInLibrary(folder) || folderPath == projectPath || folderPath.hasPrefix(descendantPrefix)
  }

  func approval(of folder: URL) -> ExtensionApproval { decisions.approval(of: folder) }

  /// Whether the user lets Claude read and drive the artifact, with its sources as they were when the user vouched for them.
  func isVouched(_ folder: URL) -> Bool { decisions.registry.isVouched(folder) }

  /// Whether a source changed outside Claude since the user vouched for the artifact.
  func vouchIsStale(_ folder: URL) -> Bool { decisions.registry.vouchIsStale(folder) }

  func webArtifactAccess(id: String) -> WebArtifactAccess? {
    guard decisions.failure == nil, let folder = localArtifacts.folder(id: id) else { return nil }
    return WebArtifactAccess(folder: folder, registry: decisions.registry)
  }

  /// What the running artifact was granted: what its approved manifest declares.
  func grants(of folder: URL) -> AppGrants {
    do {
      let manifest = try LocalArtifact.manifestData(in: folder)
      guard decisions.approval(of: folder, manifest: manifest) == .on else { return AppGrants(declared: [:]) }

      let decoded = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest)

      return decisions.registry.appGrants(of: folder, manifest: decoded) ?? decoded.grants
    } catch CocoaError.fileReadNoSuchFile {
      return AppGrants(declared: [:])
    } catch {
      log.error("Grants of \(folder.path, privacy: .private) not read: \(error.localizedDescription, privacy: .public)")
      return AppGrants(declared: [:])
    }
  }

  func loadedExtension(at path: String) -> LoadedExtension? { extensions[path] }

  /// The manifest's name, or the folder's when the manifest does not read.
  func name(of folder: URL) -> String {
    do {
      return try LocalArtifact.read(folder).manifest.name
    } catch {
      log.error("Artifact manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return folder.lastPathComponent
    }
  }

  // MARK: Loading

  /// The artifact in `folder`, registered so its addresses find it again.
  func load(_ folder: URL) -> LoadedExtension {
    let folder = LocalArtifact.canonicalFolder(folder)

    if let loaded = extensions[folder.path] { return loaded }

    do {
      _ = try localArtifacts.register(folder)
    } catch {
      log.error("Artifact \(folder.path, privacy: .public) not registered: \(error.localizedDescription, privacy: .public)")
    }

    let loaded = LoadedExtension(build: builds.build(for: folder), name: name(of: folder))

    extensions[folder.path] = loaded
    return loaded
  }

  private func monitor(_ loaded: LoadedExtension) {
    let folder = loaded.folder
    let path = folder.path
    let approval = approval(of: folder)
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

    stores[path] = ArtifactDataStore(folder: folder)
    loaded.build.observe(self) { [weak self, weak loaded] in
      guard let self, let loaded else { return }

      buildChanged(loaded)
    }
    Task { await loaded.build.current() }
    buildChanged(loaded)
  }

  /// macOS refused or dropped the folder's watch, so the registration is cleared and retried while the artifact is in use.
  private func watchFailed(_ path: String) async {
    watches[path] = nil
    extensions[path]?.print(String(localized: "Theseus stopped following edits to this folder and will try again."))

    do {
      try await Task.sleep(for: .seconds(5))
    } catch {
      return
    }

    guard watches[path] == nil, let loaded = extensions[path] else { return }

    monitor(loaded)
  }

  /// Gives the artifact a runner and loads its newest build there, as when a tab showing it comes on screen.
  func wake(_ loaded: LoadedExtension) {
    guard loaded.inUse, approval(of: loaded.folder) == .on else { return }

    monitor(loaded)
    loaded.lastShown = .now
    guard loaded.parked else { return }

    loaded.parked = false
    loaded.capacityLimited = false
    buildChanged(loaded)
  }

  /// A tab or list began showing the artifact.
  func attach(_ loaded: LoadedExtension) {
    loaded.pages += 1
    loaded.idleTask?.cancel()
    loaded.idleTask = nil
    monitor(loaded)
  }

  /// A tab or list stopped showing the artifact.
  func detach(_ loaded: LoadedExtension) {
    loaded.pages -= 1
    parkWhenIdle(loaded)
  }

  private func parkWhenIdle(_ loaded: LoadedExtension) {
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

  /// Ends the artifact's process; its builds wait until something shows it again.
  private func park(_ loaded: LoadedExtension) {
    pool.release(loaded.folder)
    loaded.capacityLimited = false
    loaded.parked = true
    loaded.runnerExited()
    loaded.announce()
    revision += 1
  }

  var registryNotice: String? {
    _ = revision
    return decisions.notice
  }

  func requireActive(_ loaded: LoadedExtension) throws {
    let name = isVouched(loaded.folder) ? loaded.name : "App \(loaded.id)"

    switch approval(of: loaded.folder) {
    case .on:
      return
    case .off:
      throw ToolFailure("\(name) is turned off.")
    case .crashed:
      throw ToolFailure("\(name) is off because it crashed.")
    case .unapproved:
      throw ToolFailure("\(name) waits for the user to click Open on its approval page.")
    }
  }

  func withSettled<Result>(_ loaded: LoadedExtension, evenIfHeld: Bool = false, work: ([CompilerDiagnostic]) async throws -> Result) async throws -> Result {
    try requireActive(loaded)
    loaded.toolUses += 1
    loaded.idleTask?.cancel()
    loaded.idleTask = nil
    defer {
      loaded.toolUses -= 1
      parkWhenIdle(loaded)
    }

    wake(loaded)
    let errors = try await loaded.settle(evenIfHeld: evenIfHeld) {
      try self.requireActive(loaded)
      guard !loaded.capacityLimited else { throw ToolFailure("All artifact runners are in use.") }
    }
    return try await work(errors)
  }

  /// Sends a new build to the artifact's runner as soon as it is made; one that fails to load leaves the one before running.
  private func buildChanged(_ loaded: LoadedExtension) {
    guard approval(of: loaded.folder) == .on else { return }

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

  private func send(_ loaded: LoadedExtension, dylib: URL, generation: Int) async {
    guard approval(of: loaded.folder) == .on, !loaded.parked else {
      if loaded.requested == generation { loaded.requested = loaded.generation }

      return
    }

    let path = loaded.folder.path
    let started = ContinuousClock.now
    let claim: (runner: any ArtifactRunner, evicted: URL?)?

    // An app runs only in its own process, so its builds wait for that process to connect.
    if let app = apps[path] {
      claim = (app, nil)
    } else if AppBundle.isApp(loaded.folder) {
      if loaded.requested == generation { loaded.requested = loaded.generation }

      return
    } else {
      claim = pool.claim(loaded.folder) { [extensions] folders in
        folders.filter { folder in
          guard let other = extensions[folder.path] else { return true }

          return other.visiblePages.isEmpty && other.toolUses == 0
        }.min { (extensions[$0.path]?.lastShown ?? .distantPast) < (extensions[$1.path]?.lastShown ?? .distantPast) }
      }
    }

    guard let (runner, evicted) = claim else {
      loaded.parked = true
      loaded.capacityLimited = true
      loaded.requested = loaded.generation
      loaded.announce()
      revision += 1
      return
    }

    if let evicted, let other = extensions[evicted.path] {
      log.info("Artifact \(other.id, privacy: .public) gave up its runner to \(loaded.id, privacy: .public)")
      other.parked = true
      other.capacityLimited = true
      other.runnerExited()
      other.announce()
    }

    do {
      let capabilities = grants(of: loaded.folder).capabilities
      let contents = try await runner.load(folder: loaded.folder, dylib: dylib, symbol: ExtensionSources.entrySymbol, generation: generation, capabilities: capabilities, drafts: drafts[path]) {
        guard self.runner(of: loaded.folder) === runner, approval(of: loaded.folder) == .on,
              let store = stores[path] else { throw CancellationError() }

        let files = try await store.files()
        guard stores[path] === store, approval(of: loaded.folder) == .on else { throw CancellationError() }

        return files
      }

      guard self.runner(of: loaded.folder) === runner else { return }

      if approval(of: loaded.folder) == .on, generation > loaded.generation {
        loaded.loaded(contents, generation: generation, name: name(of: loaded.folder))

        if runner is ProcessRunner { Task { await sendAttachments(loaded.folder) } }
        log.info("Artifact \(loaded.id, privacy: .public) build \(generation) loaded in runner \(runner.slot) in \(started.duration(to: .now), privacy: .public)")

        let lists = contents.lists.map { ExtensionRegistry.Mount(id: $0.id, title: $0.title, systemImage: $0.systemImage) }

        // Every artifact that loads gets a record, which lists it in Settings and keeps its sidebar lists across launches. An app
        // shows no lists in Theseus.
        if !AppBundle.isApp(loaded.folder), decisions.registry.artifacts[path]?.lists != lists { editRegistry { $0.artifacts[path, default: .init()].lists = lists } }
      }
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

  // MARK: Apps

  /// An app's own process said hello. Its builds load there, and it keeps the app awake while it runs, since nothing in Theseus shows
  /// an app.
  func appConnected(_ runner: ProcessRunner) {
    let path = runner.folder.path
    let replaced = apps.updateValue(runner, forKey: path)
    let loaded = load(runner.folder)

    if replaced == nil { loaded.pages += 1 }

    loaded.idleTask?.cancel()
    loaded.idleTask = nil
    // The new process holds no build yet, so the newest one loads again.
    loaded.runnerExited()
    loaded.parked = true

    if decisions.registry.artifacts[path]?.granted == nil {
      do {
        try trustApp(runner.folder)
      } catch {
        loaded.print(error.localizedDescription)
        log.error("App \(path, privacy: .public) not trusted: \(error.localizedDescription, privacy: .public)")
      }
    }

    wake(loaded)
    revision += 1
  }

  /// The app's process quit or crashed; the next one to connect loads the newest build again.
  func appDisconnected(_ runner: ProcessRunner) {
    let path = runner.folder.path
    guard apps[path] === runner else { return }

    apps[path] = nil
    guard let loaded = extensions[path] else { return }

    loaded.pages -= 1
    loaded.runnerExited()
    loaded.parked = true
    loaded.announce()
    revision += 1
    parkWhenIdle(loaded)
  }

  func isAppConnected(_ folder: URL) -> Bool { apps[ExtensionRegistry.key(for: folder)] != nil }

  /// The app's own process and its data store, while both exist.
  func appProcess(of folder: URL) -> (runner: ProcessRunner, store: ArtifactDataStore)? {
    let path = ExtensionRegistry.key(for: folder)
    guard let runner = apps[path], let store = stores[path] else { return nil }

    return (runner, store)
  }

  /// Sends the app's process every data file that differs from what it has, after a restore or a data tool changed many at once, and
  /// the attachments with their unused flags.
  func resendData(_ folder: URL) async {
    guard let (runner, store) = appProcess(of: folder) else { return }

    do {
      if let changes = try await store.changes(names: nil), appProcess(of: folder)?.runner === runner { runner.setFileChanges(folder: runner.folder, changes: changes) }
    } catch is CancellationError {
      return
    } catch {
      log.error("Data of \(folder.path, privacy: .public) not sent: \(error.localizedDescription, privacy: .public)")
    }

    await sendAttachments(folder)
  }

  /// An app Theseus made runs from the start with no grants. It keeps running through every later change to its manifest, and what a
  /// change asks for waits for the person's click (`grantApp`). Running it vouches for nothing: Claude reads and drives only an app
  /// the user made in Theseus or kept from an artifact they vouched for (`vouchForApp`).
  private func trustApp(_ folder: URL) throws {
    let path = ExtensionRegistry.key(for: folder)
    let saved = editRegistry { registry in
      if registry.artifacts[path]?.granted == nil { registry.artifacts[path, default: .init()].granted = [:] }
    }
    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }
  }

  /// The sources the user vouched for, while they still match the folder; nil otherwise.
  func vouchedSources(of folder: URL) -> [String: String]? {
    isVouched(folder) ? decisions.registry.artifacts[ExtensionRegistry.key(for: folder)]?.vouch : nil
  }

  /// Records the user's vouch for an app: `sources` carried from the artifact Keep as App moved, or for an app the user just made with
  /// New Theseus App, its sources as they are now.
  func vouchForApp(_ folder: URL, sources: [String: String]? = nil) throws {
    let key = ExtensionRegistry.key(for: folder)
    let vouch = try sources ?? LocalArtifact.sourceHashes(in: folder)
    guard editRegistry({ $0.artifacts[key, default: .init()].vouch = vouch }) else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }
  }

  /// What the app's manifest declares beyond its grants, as approval page lines; empty when nothing waits.
  func pendingGrantLines(of folder: URL) -> [String] {
    do {
      let manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: LocalArtifact.manifestData(in: folder))
      let pending = decisions.registry.pendingGrants(of: folder, manifest: manifest)
      guard !pending.isEmpty else { return [] }

      let grants = AppGrants(declared: pending)

      return (grants.capabilities.isEmpty ? [] : grants.approvalLines(marking: [])) + (grants.unknown.isEmpty ? [] : [String(localized: .artifactApprovalNewer)])
    } catch {
      log.error("Manifest of \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  /// The person's click on the panel's card: the app is granted every capability its manifest declares now that this Theseus knows.
  func grantApp(_ folder: URL) throws {
    let path = ExtensionRegistry.key(for: folder)
    let manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: LocalArtifact.manifestData(in: folder))
    let known = (manifest.capabilities ?? [:]).filter { AppCapability(rawValue: $0.key) != nil }
    let saved = editRegistry { $0.artifacts[path, default: .init()].granted = known }
    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }

    runner(of: folder)?.setCapabilities(folder: folder, capabilities: grants(of: folder).capabilities)
  }

  // MARK: What runners send

  /// A line the slot's artifact logged, cut to 2,000 characters, and at most 50 lines a second.
  private func logged(_ slot: Int, _ line: String) {
    guard let folder = folder(in: slot), let loaded = extensions[folder.path] else { return }

    let second = Int(Date.now.timeIntervalSince1970)

    if loaded.logBudget.second != second { loaded.logBudget = (second, 0) }

    loaded.logBudget.count += 1

    if loaded.logBudget.count == 51 { loaded.print("(More than 50 lines in a second; the rest of this second's lines were dropped.)") }

    guard loaded.logBudget.count <= 50 else { return }

    loaded.print(String(line.prefix(2000)))
  }

  /// Writes a data file the slot's artifact set, or with nil data removes a record.
  private func write(_ slot: Int, _ name: String, _ data: Data?, _ expected: Data?) async -> (Data?, String?) {
    guard let folder = folder(in: slot), let store = stores[folder.path], let loaded = extensions[folder.path],
          approval(of: folder) == .on else { return (nil, "This artifact is stopped.") }

    do {
      let (change, failure) = try await store.write(name, data: data, expected: expected)
      guard stores[folder.path] === store, self.folder(in: slot) == folder else { return (nil, "This artifact is stopped.") }

      if let failure { loaded.print(failure) }

      return (change, failure)
    } catch {
      return (nil, error.localizedDescription)
    }
  }

  private func keepDrafts(_ slot: Int, _ drafts: Data) {
    guard let folder = folder(in: slot) else { return }

    self.drafts[folder.path] = drafts.isEmpty ? nil : drafts
  }

  /// Replaces data files as one change, in turn with the runner's writes when the artifact has a store.
  func saveBatch(_ changes: [String: Data?], replacing expected: [String: Data?], in folder: URL) async throws {
    guard let store = stores[folder.path] else { return try ArtifactRoutes.saveBatch(changes, replacing: expected, in: folder) }

    try await store.writeBatch(changes, replacing: expected)
  }

  private func answer(slot: Int, windowId: String, request: Data) async throws -> Data {
    guard let folder = folder(in: slot) else { throw ToolFailure("The artifact is not running.") }
    guard request.count <= 1 << 20 else { throw ToolFailure("The request is larger than 1 MB.") }

    return try await answer(folder: folder.path, windowId: windowId, request: request)
  }

  // MARK: Artifact data

  /// What the running artifact's kit found in the collections its views have read: counts, records that do not decode and keys the
  /// record types do not have.
  func loadReport(of folder: URL) async throws -> ArtifactLoadReport {
    try JSONDecoder().decode(ArtifactLoadReport.self, from: await runner(for: folder).loadReport(folder: folder))
  }

  /// The same watch handles approval, source builds and data for each visible or tool-used artifact.
  private func folderChanged(_ path: String, _ change: TreeFileChange) async {
    guard let loaded = extensions[path] else { return }
    guard approval(of: loaded.folder) == .on else {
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

    guard let runner = runner(of: loaded.folder), let store = stores[path] else { return }

    if names?.isEmpty != true {
      do {
        if let changes = try await store.changes(names: names), stores[path] === store, self.runner(of: loaded.folder) === runner {
          runner.setFileChanges(folder: loaded.folder, changes: changes)
        }
      } catch is CancellationError {
        return
      } catch {
        loaded.print(error.localizedDescription)
      }
    }

    // A new attachment, or a record that now names one, changes the attachments' unused flags.
    if runner is ProcessRunner { await sendAttachments(loaded.folder) }
  }

  // MARK: Windows

  /// The first time a project window comes to the front it registers the artifacts in its scope that declared sidebar lists, so their
  /// segments show; every time, it shows any crash notice waiting for one of them. Restored windows and new ones both pass here, and a
  /// window hidden at launch loads nothing.
  func windowBecameMain(_ window: ProjectWindowController) {
    if !windows.contains(where: { $0 === window }) {
      windows.append(window)

      for folder in recorded(in: window.project) where approval(of: folder) == .on && !(decisions.registry.artifacts[folder.path]?.lists.isEmpty ?? true) { _ = load(folder) }

      revision += 1
    }

    showNotice(in: window)
  }

  func closeWindow(_ window: ProjectWindowController) {
    windows.removeAll { $0 === window }
    forgetWindow(window)
    revision += 1
  }

  /// The recorded artifacts a project window shows whose folders are still there, sorted by path.
  private func recorded(in project: URL) -> [URL] {
    decisions.registry.artifacts.keys.sorted().map { URL(filePath: $0, directoryHint: .isDirectory) }.filter { folder in
      Self.isInScope(folder, project: project) && FileManager.default.fileExists(atPath: LocalArtifact.manifestFile(in: folder).path)
    }
  }

  /// The projects of the open windows, each once.
  var projects: [URL] {
    _ = revision
    var seen = Set<String>()

    return windows.map(\.project).filter { seen.insert($0.standardizedFileURL.path).inserted }
  }

  /// The artifacts in the library, read again whenever an artifact changes state or loads.
  var libraryArtifacts: [LocalArtifact] {
    _ = revision

    return LocalArtifacts.libraryFolders().compactMap { folder in
      do {
        return try LocalArtifact.read(folder)
      } catch {
        log.error("Library artifact \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }

  /// The library's artifacts, then those each project has loaded, as Settings lists them.
  func entries(in projects: [URL]) -> [ExtensionEntry] {
    _ = revision
    var seen = Set<String>()
    let library = LocalArtifacts.libraryFolders().map { ($0, nil as URL?) }
    let projectFolders = projects.sorted { $0.standardizedFileURL.path.count > $1.standardizedFileURL.path.count }.flatMap { project in
      recorded(in: project).filter { !LocalArtifacts.isInLibrary($0) }.map { ($0, Optional(project)) }
    }

    return (library + projectFolders).compactMap { folder, project in
      let folder = LocalArtifact.canonicalFolder(folder)
      // An app is listed before it has any Swift files.
      guard seen.insert(folder.path).inserted, LocalArtifact.isNative(folder) || AppBundle.isApp(folder) else { return nil }

      return ExtensionEntry(folder: folder, project: project, name: name(of: folder), state: state(of: folder), isApp: AppBundle.isApp(folder))
    }
  }

  private func state(of folder: URL) -> ExtensionEntry.State {
    switch approval(of: folder) {
    case .unapproved: return .unapproved
    case .off: return .off
    case .crashed: return .crashed
    case .on: break
    }

    guard let loaded = extensions[folder.path] else { return .idle }

    switch loaded.build.result {
    case .failed, .unavailable:
      return .buildFailed
    case .built(_, let generation):
      if loaded.failure?.generation == generation { return .buildFailed }
    case nil:
      break
    }

    if loaded.parked { return .idle }

    return loaded.contents == nil ? .building : .running
  }

  func knownSidebarTitles(of folder: URL) -> [String] {
    decisions.registry.artifacts[ExtensionRegistry.key(for: folder)]?.lists.map(\.title) ?? []
  }

  /// What the folder's last approved manifest declared, nil before any approval.
  func approved(_ folder: URL) -> ExtensionRegistry.Approved? { decisions.registry.artifacts[ExtensionRegistry.key(for: folder)]?.approved }

  /// A line per capability of `grants` for the approval page, each one the folder's last approval did not cover marked as new.
  func approvalLines(for folder: URL, grants: AppGrants) -> [String] { grants.approvalLines(marking: approved(folder)?.added(in: grants) ?? []) }

  /// The sidebar lists of the artifacts in the window's scope, as their last loaded builds declared them. One turned off or crashed
  /// keeps its lists, which then say why it stopped.
  func sidebarLists(in window: ProjectWindowController) -> [ExtensionListEntry] {
    _ = revision
    guard windows.contains(where: { $0 === window }) else { return [] }

    return recorded(in: window.project).flatMap { folder -> [ExtensionListEntry] in
      let lists = decisions.registry.artifacts[folder.path]?.lists ?? []
      guard !lists.isEmpty, !AppBundle.isApp(folder) else { return [] }

      let name = name(of: folder)

      return lists.map { ExtensionListEntry(title: $0.title, systemImage: $0.systemImage, artifactName: name, folder: folder, address: address(of: folder, list: $0.id)) }
    }
  }

  // MARK: On and off

  /// Turns an artifact on or off. Turning on also clears a crash. An artifact turned off gives up its runner, and its tabs and lists
  /// say it is off. A registry that can't be saved puts up an error on `window`; nil only logs it, for a caller that shows the
  /// registry's notice itself.
  func setEnabled(_ enabled: Bool, _ folder: URL, window: NSWindow?) {
    let path = ExtensionRegistry.key(for: folder)
    let saved = editRegistry(stopping: enabled ? nil : (path, false)) { registry in
      if enabled {
        registry.artifacts[path]?.enabled = true
        registry.artifacts[path]?.crashed = false
      }
    }

    if !saved, let notice = registryNotice {
      showError(ToolFailure(notice), as: "Artifact Decision Could Not Be Saved", on: window)
    }

    if enabled {
      if saved { start(folder) }

      return
    }

    stop(path)
  }

  private func start(_ folder: URL) {
    let loaded = load(folder)

    if loaded.visiblePages.isEmpty {
      monitor(loaded)
    } else {
      wake(loaded)
    }

    loaded.announce()
    revision += 1
  }

  struct ManifestChanged: Error {}

  /// Records the user's approval of the manifest of `expectedHash`, so the artifact runs with what it declares until the manifest
  /// changes, and with `vouch` the user's vouch for its sources as they are now. A capability this Theseus does not know refuses it,
  /// and an app from a link is never vouched for.
  func trust(_ folder: URL, expectedHash: String, vouch: Bool) throws {
    let folder = LocalArtifact.canonicalFolder(folder)
    let manifest = try LocalArtifact.manifestData(in: folder)
    let hash = LocalArtifact.hash(manifest)
    guard expectedHash == hash else { throw ManifestChanged() }

    let grants = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest).grants
    let linked = try AppSource.read(appFolder: folder) != nil

    guard grants.unknown.isEmpty else { throw ToolFailure("\(name(of: folder)) declares \(grants.unknown.joined(separator: ", ")), which this Theseus does not know.") }
    if grants.allows(.conversations), linked { throw ToolFailure(String(localized: .artifactApprovalLinkedConversations)) }

    let sources = vouch && !linked ? try LocalArtifact.sourceHashes(in: folder) : nil

    // A build already in a runner keeps it; the grants go ahead of the scenes that starting shows.
    runner(of: folder)?.setCapabilities(folder: folder, capabilities: grants.capabilities)

    let saved = editRegistry { $0.recordApproval(of: folder, manifestHash: hash, grants: grants, vouch: sources) }

    guard saved else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }

    if let slot = pool.runner(of: folder)?.slot { resendWindows(slot: slot) }

    start(folder)
  }

  /// The user vouches again for an artifact whose sources changed outside Claude, as they are now.
  func vouch(for folder: URL, window: NSWindow?) {
    guard approval(of: folder) == .on, vouchIsStale(folder) else { return }

    let key = ExtensionRegistry.key(for: folder)

    do {
      let sources = try LocalArtifact.sourceHashes(in: folder)
      guard editRegistry({ $0.artifacts[key]?.vouch = sources }) else { throw ToolFailure(registryNotice ?? String(localized: .artifactApprovalNotSaved)) }
    } catch {
      showError(error, as: String(localized: .artifactVouchFailed), on: window)
    }

    extensions[key]?.announce()
  }

  /// A Theseus session's Write, Edit, MultiEdit or NotebookEdit saved `file`, so a source of an artifact the user vouched for keeps
  /// its vouch. Changes made any other way are outside edits.
  func sessionWrote(_ file: URL) {
    let path = LocalArtifact.canonicalFolder(file).path
    guard decisions.registry.artifacts.contains(where: { $0.value.vouch != nil && path.hasPrefix($0.key + "/") }) else { return }

    var changed: [String] = []
    editRegistry { changed = $0.vouchForWrite(of: file) }

    for key in changed { extensions[key]?.announce() }
  }

  /// The app's fetcher, with the hosts its approved manifest lists.
  func fetcher(for folder: URL) -> AppFetcher {
    let path = ExtensionRegistry.key(for: folder)
    let hosts = grants(of: folder).hosts

    if let held = fetchers[path], held.hosts == hosts { return held.fetcher }

    let fetcher = AppFetcher(hosts: hosts)
    fetchers[path] = (hosts, fetcher)
    return fetcher
  }

  func installLinkedApp(_ folder: URL, requiresApproval: Bool, install: () throws -> Void) throws {
    let path = ExtensionRegistry.key(for: folder)

    // Stopped first, so no save lands in the old folder between copying its data files and swapping the entry.
    stop(path)
    defer { if extensions[path] != nil { start(folder) } }
    try install()

    if requiresApproval {
      let saved = editRegistry(stopping: (path, false)) { $0.artifacts[path] = nil }
      guard saved else {
        throw ToolFailure(registryNotice ?? String(localized: .appLinkOldApprovalNotRemoved))
      }
    }
  }

  /// Stops an app that came from a link, forgets its approval and moves its library entry, source record included, to the Trash.
  func removeLinkedApp(_ folder: URL) throws {
    let folder = LocalArtifact.canonicalFolder(folder)

    guard try AppSource.read(appFolder: folder) != nil else { throw ToolFailure("This artifact has no linked app to remove.") }

    try FileManager.default.trashItem(at: folder.deletingLastPathComponent(), resultingItemURL: nil)
    forgetApp(folder)
  }

  /// Stops a library entry that was moved to the Trash and forgets its approval, data and drafts.
  func forgetApp(_ folder: URL) {
    let path = ExtensionRegistry.key(for: folder)

    stop(path)
    extensions[path] = nil
    fetchers[path] = nil
    sends[path] = nil
    drafts[path] = nil
    localArtifacts.forget(folder)
    editRegistry(stopping: (path, false)) { $0.artifacts[path] = nil }
    revision += 1
  }

  /// Stops the artifact's builds, closes its watcher and ends its process.
  private func stop(_ path: String) {
    watches.removeValue(forKey: path)?.cancel()

    if let loaded = extensions[path] {
      loaded.idleTask?.cancel()
      loaded.idleTask = nil
      stopBuilding(loaded)
    }

    revision += 1
  }

  private func stopBuilding(_ loaded: LoadedExtension) {
    stores.removeValue(forKey: loaded.folder.path)?.stop()
    loaded.build.stopObserving(self)
    park(loaded)
  }

  @discardableResult
  private func editRegistry(stopping stop: (path: String, crashed: Bool)? = nil, _ edit: (inout ExtensionRegistry) -> Void) -> Bool {
    let prior = extensions.mapValues { approval(of: $0.folder) }
    let saved = decisions.edit(stopping: stop, edit)

    if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }

    for (path, loaded) in extensions where prior[path] != approval(of: loaded.folder) {
      if approval(of: loaded.folder) == .on {
        start(loaded.folder)
      } else {
        self.stop(path)
        monitor(loaded)
      }
    }

    revision += 1
    return saved
  }

  // MARK: Crashes

  /// The app's executable as it is on disk now: its file number and modification time, or nothing while it is being replaced.
  private static func executableStamp() -> String {
    guard let path = Bundle.main.executablePath else { return "" }

    do {
      let attributes = try FileManager.default.attributesOfItem(atPath: path)
      return "\(attributes[.systemFileNumber] as? Int ?? 0) \((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    } catch {
      return ""
    }
  }

  /// A runner holds one artifact, so the one it held crashed, whatever it was doing. An install or update that replaces the app on
  /// disk makes the system end its runners, so an artifact's first exit after each replacement is no crash and it starts again.
  private func runnerExited(_ slot: Int) {
    guard let folder = pool.folder(in: slot) else { return }

    pool.exited(slot)
    guard !quitting, let loaded = extensions[folder.path] else { return }

    let stamp = Self.executableStamp()

    if stamp != launchedExecutable, restartedAfterReplacement[folder.path] != stamp {
      log.notice("Artifact \(loaded.id, privacy: .public) lost runner \(slot) when the app was replaced on disk")
      restartedAfterReplacement[folder.path] = stamp
      loaded.runnerExited()
      loaded.parked = true
      loaded.announce()
      revision += 1
      wake(loaded)
      return
    }

    log.error("Artifact \(loaded.id, privacy: .public) crashed runner \(slot)")
    loaded.runnerExited()
    loaded.parked = true
    markCrashed(folder.path)
  }

  private func markCrashed(_ path: String) {
    editRegistry(stopping: (path, true)) { _ in }
    stop(path)

    if !unnoticed.contains(path) { unnoticed.append(path) }

    for window in windows { showNotice(in: window) }
  }

  /// Shows the first unshown crash notice for an artifact in the window's scope, then the next once it closes.
  private func showNotice(in window: ProjectWindowController) {
    guard let path = unnoticed.first(where: { Self.isInScope(URL(filePath: $0), project: window.project) }), let sheetWindow = window.window else { return }

    let folder = URL(filePath: path, directoryHint: .isDirectory)
    let alert = NSAlert()

    unnoticed.removeAll { $0 == path }
    alert.messageText = String(localized: .extensionCrashedNotice(name: name(of: folder)))
    if let notice = registryNotice { alert.informativeText = notice }

    alert.addButton(withTitle: String(localized: .commonOk))
    alert.addButton(withTitle: String(localized: .extensionTurnOn))
    alert.beginSheetModal(for: sheetWindow) { [weak self, weak window] response in
      guard let self else { return }

      if response == .alertSecondButtonReturn { setEnabled(true, folder, window: window?.window) }

      if let window { showNotice(in: window) }
    }
  }

  /// Theseus is quitting, which ends the runners too, and that is no crash.
  func quit() { quitting = true }
}

/// A native artifact as the Artifacts menu and Settings list it.
struct ExtensionEntry: Identifiable {
  enum State {
    case unapproved, off, crashed, building, buildFailed, running, idle

    var title: String {
      switch self {
      case .unapproved: String(localized: .extensionStateUnapproved)
      case .off: String(localized: .extensionStateOff)
      case .crashed: String(localized: .extensionStateCrashed)
      case .building: String(localized: .extensionStateBuilding)
      case .buildFailed: String(localized: .extensionBuildFailed)
      case .running: String(localized: .extensionStateRunning)
      case .idle: String(localized: .extensionStateIdle)
      }
    }
  }

  let folder: URL
  /// The project whose folder holds it, nil for one in the library.
  let project: URL?
  let name: String
  let state: State
  /// A library entry that runs as its own app.
  let isApp: Bool

  var id: String { folder.path }
}

/// A sidebar list of an artifact in a window's scope. Its address names the list and keys its segment.
struct ExtensionListEntry: Hashable {
  let title: String
  let systemImage: String
  let artifactName: String
  let folder: URL
  let address: MountAddress
}
