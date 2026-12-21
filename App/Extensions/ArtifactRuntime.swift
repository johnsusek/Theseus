import AppKit
import ExtensionFoundation
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// Builds native artifact folders and loads each build into a runner of the pool, one sandboxed process per artifact. A runner that
/// exits without Theseus asking crashed its artifact, which is turned off with a notice. It holds what the user decided (`trust`), what
/// artifacts ask of Theseus (`context`) and Claude's changes to apps (`changes`).
@MainActor @Observable
final class ArtifactRuntime {
  @ObservationIgnored private let builds: ExtensionBuilds
  @ObservationIgnored private let localArtifacts: LocalArtifacts
  /// Owns the runtime, so it is held unowned.
  @ObservationIgnored private unowned let services: AppServices
  @ObservationIgnored private(set) lazy var trust = ArtifactTrust(runtime: self, localArtifacts: localArtifacts)
  @ObservationIgnored private(set) lazy var context = ContextService(runtime: self, services: services)
  @ObservationIgnored private(set) lazy var changes = AppChanges(runtime: self)
  /// What runners and app processes send, filed by their slot.
  @ObservationIgnored private(set) lazy var hostCalls = RunnerHostCalls(
    log: { [weak self] slot, line in self?.logged(slot, line) },
    write: { [weak self] slot, name, data, expected in await self?.write(slot, name, data, expected) ?? (nil, "Theseus is quitting.") },
    keepDrafts: { [weak self] slot, drafts in self?.keepDrafts(slot, drafts) },
    request: { [weak self] slot, window, request in
      guard let self else { throw ToolFailure("Theseus is quitting.") }

      return try await answer(slot: slot, windowId: window, request: request)
    },
    connected: { [weak self] slot in self?.context.resendWindows(slot: slot) },
    exited: { [weak self] slot in self?.runnerExited(slot) }
  )
  @ObservationIgnored private(set) lazy var pool = RunnerPool(calls: hostCalls)
  /// The apps whose own processes are connected, by folder path.
  @ObservationIgnored private var apps: [String: ProcessRunner] = [:]
  @ObservationIgnored private var stores: [String: ArtifactDataStore] = [:]
  @ObservationIgnored private var watches: [String: Task<Void, Never>] = [:]
  /// Every artifact met in this launch, by folder path; only those that are on build.
  @ObservationIgnored private var extensions: [String: LoadedExtension] = [:]
  /// The open project windows.
  @ObservationIgnored private var windows: [ProjectWindowController] = []
  @ObservationIgnored private var quitting = false
  @ObservationIgnored private let launchedExecutable = ArtifactRuntime.executableStamp()
  /// The executable each artifact was last restarted for, by folder, so a runner that keeps exiting after a replacement counts as a crash.
  @ObservationIgnored private var restartedAfterReplacement: [String: String] = [:]
  /// Each artifact's unsaved edits as its runner last reported them, by folder, handed to its next process. The runner reports at
  /// most every 200 ms, so parking, eviction or a crash loses only the edits of that last moment.
  @ObservationIgnored private var drafts: [String: Data] = [:]
  /// Folders turned off for a crash whose notice no window has shown yet.
  @ObservationIgnored private var unnoticed: [String] = []
  /// Changes with any artifact's state, build or windows, so the lists that show artifacts follow.
  private(set) var revision = 0

  init(services: AppServices) {
    let bundle = Bundle.main.bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
    let sdk = ExtensionSDK(modules: bundle.appending(path: "Resources/ExtensionSDK", directoryHint: .isDirectory), frameworks: bundle.appending(path: "Frameworks", directoryHint: .isDirectory))

    self.services = services
    localArtifacts = services.localArtifacts
    builds = ExtensionBuilds(sdk: sdk, directory: ExtensionRunner.buildCache, moduleCache: ExtensionRunner.moduleCache)
  }

  /// The runner identity an artifact's tab or list shows a scene of, known once its runner has started.
  func identity(of folder: URL) -> AppExtensionIdentity? { pool.identity(of: folder) }

  /// The runner that runs the artifact now.
  func runner(for folder: URL) throws -> any ArtifactRunner {
    guard let runner = runner(of: folder) else { throw ToolFailure("The artifact is not running.") }

    return runner
  }

  /// An app's own process, or the pool's runner that holds the artifact.
  func runner(of folder: URL) -> (any ArtifactRunner)? { apps[ExtensionRegistry.key(for: folder)] ?? pool.runner(of: folder) }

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
    guard loaded.inUse, trust.approval(of: loaded.folder) == .on else { return }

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

  func withSettled<Result>(_ loaded: LoadedExtension, evenIfHeld: Bool = false, work: ([CompilerDiagnostic]) async throws -> Result) async throws -> Result {
    try trust.requireActive(loaded)
    loaded.toolUses += 1
    loaded.idleTask?.cancel()
    loaded.idleTask = nil
    defer {
      loaded.toolUses -= 1
      parkWhenIdle(loaded)
    }

    wake(loaded)
    let errors = try await loaded.settle(evenIfHeld: evenIfHeld) {
      try self.trust.requireActive(loaded)
      guard !loaded.capacityLimited else { throw ToolFailure("All artifact runners are in use.") }
    }
    return try await work(errors)
  }

  /// Sends a new build to the artifact's runner as soon as it is made; one that fails to load leaves the one before running.
  private func buildChanged(_ loaded: LoadedExtension) {
    guard trust.approval(of: loaded.folder) == .on else { return }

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
    guard trust.approval(of: loaded.folder) == .on, !loaded.parked else {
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
      let capabilities = trust.grants(of: loaded.folder).capabilities
      let contents = try await runner.load(folder: loaded.folder, dylib: dylib, symbol: ExtensionSources.entrySymbol, generation: generation, capabilities: capabilities, drafts: drafts[path]) {
        guard self.runner(of: loaded.folder) === runner, trust.approval(of: loaded.folder) == .on,
              let store = stores[path] else { throw CancellationError() }

        let files = try await store.files()
        guard stores[path] === store, trust.approval(of: loaded.folder) == .on else { throw CancellationError() }

        return files
      }

      guard self.runner(of: loaded.folder) === runner else { return }

      if trust.approval(of: loaded.folder) == .on, generation > loaded.generation {
        loaded.loaded(contents, generation: generation, name: name(of: loaded.folder))

        if runner is ProcessRunner { Task { await sendAttachments(loaded.folder) } }
        log.info("Artifact \(loaded.id, privacy: .public) build \(generation) loaded in runner \(runner.slot) in \(started.duration(to: .now), privacy: .public)")

        // An app shows no lists in Theseus.
        if !AppBundle.isApp(loaded.folder) { trust.recordLists(of: loaded) }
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

    do {
      try trust.trustApp(runner)
    } catch {
      loaded.print(error.localizedDescription)
      log.error("App \(path, privacy: .public) not trusted: \(error.localizedDescription, privacy: .public)")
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

  // MARK: Attachments

  /// Copies the file at `url` into the app in `folder`, such as a file attached to the app panel's prompt, and returns the copy's
  /// attachment. Claude reads its preview and writes its path into records.
  func importAttachment(at url: URL, into folder: URL) async throws -> AppAttachments.Attachment {
    let handle = try FileHandle(forReadingFrom: url)
    defer {
      do {
        try handle.close()
      } catch {
        log.error("Attachment source not closed: \(error.localizedDescription, privacy: .public)")
      }
    }

    return try await importAttachment(handle, named: url.lastPathComponent, into: folder)
  }

  /// A file dropped on one of the app's windows, which its shell opened. Returns the encoded attachment and its path in the app.
  func importAttachment(named name: String, from handle: FileHandle, into folder: URL) async throws -> (encoded: Data, path: String) {
    let attachment = try await importAttachment(handle, named: name, into: folder)

    return (try JSONEncoder().encode(Self.kitAttachment(attachment)), attachment.path)
  }

  private func importAttachment(_ handle: FileHandle, named name: String, into folder: URL) async throws -> AppAttachments.Attachment {
    guard AppBundle.isApp(folder) else { throw ToolFailure("Only an app takes attachments.") }

    let attachment = try await Task.detached { try AppAttachments(folder: folder).importFile(name: name, from: handle) }.value

    await sendAttachments(folder)
    return attachment
  }

  /// Sends the app's process its attachments with their unused flags, when the list changed since the last send.
  func sendAttachments(_ folder: URL) async {
    guard let (runner, store) = appProcess(of: folder) else { return }

    do {
      let encoded = try JSONEncoder().encode(try await store.attachments().map(Self.kitAttachment))
      guard appProcess(of: folder)?.runner === runner else { return }

      runner.setAttachments(encoded)
    } catch is CancellationError {
    } catch {
      log.error("Attachments of \(folder.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func kitAttachment(_ attachment: AppAttachments.Attachment) -> TheseusAttachment {
    TheseusAttachment(path: attachment.path, name: attachment.name, added: attachment.added, bytes: attachment.bytes, isImage: attachment.isImage, isUnused: attachment.isUnused)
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
          trust.approval(of: folder) == .on else { return (nil, "This artifact is stopped.") }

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

    return try await context.answer(folder: folder.path, windowId: windowId, request: request)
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
    guard trust.approval(of: loaded.folder) == .on else {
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

      for folder in trust.recorded(in: window.project) where trust.approval(of: folder) == .on && !(trust.lists(at: folder.path)?.isEmpty ?? true) { _ = load(folder) }

      revision += 1
    }

    showNotice(in: window)
  }

  func closeWindow(_ window: ProjectWindowController) {
    windows.removeAll { $0 === window }
    context.forgetWindow(window)
    revision += 1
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
      trust.recorded(in: project).filter { !LocalArtifacts.isInLibrary($0) }.map { ($0, Optional(project)) }
    }

    return (library + projectFolders).compactMap { folder, project in
      let folder = LocalArtifact.canonicalFolder(folder)
      // An app is listed before it has any Swift files.
      guard seen.insert(folder.path).inserted, LocalArtifact.isNative(folder) || AppBundle.isApp(folder) else { return nil }

      return ExtensionEntry(folder: folder, project: project, name: name(of: folder), state: state(of: folder), isApp: AppBundle.isApp(folder))
    }
  }

  private func state(of folder: URL) -> ExtensionEntry.State {
    switch trust.approval(of: folder) {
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

  /// The sidebar lists of the artifacts in the window's scope, as their last loaded builds declared them. One turned off or crashed
  /// keeps its lists, which then say why it stopped.
  func sidebarLists(in window: ProjectWindowController) -> [ExtensionListEntry] {
    _ = revision
    guard windows.contains(where: { $0 === window }) else { return [] }

    return trust.recorded(in: window.project).flatMap { folder -> [ExtensionListEntry] in
      let lists = trust.lists(at: folder.path) ?? []
      guard !lists.isEmpty, !AppBundle.isApp(folder) else { return [] }

      let name = name(of: folder)

      return lists.map { ExtensionListEntry(mount: $0, artifactName: name, folder: folder, address: address(of: folder, list: $0.id)) }
    }
  }

  // MARK: On and off

  func start(_ folder: URL) {
    let loaded = load(folder)

    if loaded.visiblePages.isEmpty {
      monitor(loaded)
    } else {
      wake(loaded)
    }

    loaded.announce()
    revision += 1
  }

  /// Stops a library entry that was moved to the Trash and forgets its approval, data and drafts.
  func forgetApp(_ folder: URL) {
    let path = ExtensionRegistry.key(for: folder)

    stop(path)
    extensions[path] = nil
    context.forget(path)
    changes.forget(path)
    drafts[path] = nil
    localArtifacts.forget(folder)
    trust.forgetEntry(at: path)
    revision += 1
  }

  /// Stops the artifact's builds, closes its watcher and ends its process.
  func stop(_ path: String) {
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

  /// Runs a registry edit, then starts or stops each artifact met in this launch whose approval the edit changed.
  func followApprovals(_ edit: () -> Bool) -> Bool {
    let prior = extensions.mapValues { trust.approval(of: $0.folder) }
    let saved = edit()

    for (path, loaded) in extensions where prior[path] != trust.approval(of: loaded.folder) {
      if trust.approval(of: loaded.folder) == .on {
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
    trust.recordCrash(at: path)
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
    if let notice = trust.registryNotice { alert.informativeText = notice }

    alert.addButton(withTitle: String(localized: .commonOk))
    alert.addButton(withTitle: String(localized: .extensionTurnOn))
    alert.beginSheetModal(for: sheetWindow) { [weak self, weak window] response in
      guard let self else { return }

      if response == .alertSecondButtonReturn { trust.setEnabled(true, folder, window: window?.window) }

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
  let mount: TheseusCore.Mount
  let artifactName: String
  let folder: URL
  let address: MountAddress
}
