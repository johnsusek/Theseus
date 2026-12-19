import AppKit
import ExtensionFoundation
import TheseusCore

/// Builds native artifact folders and loads each build into a runner of the pool, one sandboxed process per artifact. A runner that
/// exits without Theseus asking crashed its artifact, which is turned off with a notice.
@MainActor @Observable
final class ExtensionLoader {
  @ObservationIgnored private let builds: ExtensionBuilds
  @ObservationIgnored private let localArtifacts: LocalArtifacts
  @ObservationIgnored private let decisions = ExtensionDecisions(store: ExtensionStore(folder: LocalArtifacts.library))
  @ObservationIgnored private(set) lazy var pool = RunnerPool(calls: RunnerHostCalls(
    log: { [weak self] slot, line in self?.logged(slot, line) },
    write: { [weak self] slot, name, data, expected in self?.write(slot, name, data, expected) ?? (nil, "Theseus is quitting.") },
    request: { [weak self] slot, window, request in
      guard let self else { throw ToolFailure("Theseus is quitting.") }

      return try await answer(slot: slot, windowId: window, request: request)
    },
    connected: { [weak self] slot in self?.resendWindows(slot: slot) },
    exited: { [weak self] slot in self?.runnerExited(slot) }
  ))
  /// Started artifacts by folder path, each with the data files the runner last got, and the watch that sends it changed ones.
  @ObservationIgnored private var stores: [String: (snapshot: ArtifactRoutes.Snapshot, revision: Int, watch: Task<Void, Never>)] = [:]
  /// The windows whose state the runners mirror for artifacts' contexts.
  @ObservationIgnored var mirrors: [ExtensionWindowMirror] = []
  /// Every artifact met in this launch, by folder path; only those that are on build.
  @ObservationIgnored private var extensions: [String: LoadedExtension] = [:]
  /// The open project windows.
  @ObservationIgnored private var windows: [ProjectWindowController] = []
  @ObservationIgnored private var quitting = false
  /// Each app's fetches, by folder, made again when its approved hosts change.
  @ObservationIgnored private var fetchers: [String: (hosts: [String], fetcher: AppFetcher)] = [:]
  @ObservationIgnored let asks = AppAsk()
  /// Each app's last `send_to_app`, by folder: the data files it replaced and what it wrote, for one undo.
  @ObservationIgnored var sends: [String: (old: [String: Data], new: [String: Data])] = [:]
  /// Folders turned off for a crash whose notice no window has shown yet.
  @ObservationIgnored private var unnoticed: [String] = []
  /// Changes with any artifact's state, build or windows, so the lists that show artifacts follow.
  private(set) var revision = 0

  /// The largest data file an artifact may write, and all its data files together.
  static let fileLimit = 1 << 20
  static let folderLimit = 10 << 20

  init(localArtifacts: LocalArtifacts) {
    let bundle = Bundle.main.bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
    let sdk = ExtensionSDK(modules: bundle.appending(path: "Resources/ExtensionSDK", directoryHint: .isDirectory), frameworks: bundle.appending(path: "Frameworks", directoryHint: .isDirectory))

    self.localArtifacts = localArtifacts
    // The runners' sandbox reads builds from this folder only.
    builds = ExtensionBuilds(sdk: sdk, directory: URL.cachesDirectory.appending(path: "net.johnsolo.Theseus/Extensions", directoryHint: .isDirectory))

    if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }
  }

  /// The runner identity an artifact's tab or list shows a scene of, known once its runner has started.
  func identity(of folder: URL) -> AppExtensionIdentity? { pool.identity(of: folder) }

  /// The runner that runs the artifact now.
  func runner(for folder: URL) throws -> ExtensionRunner {
    guard let runner = pool.runner(of: folder) else { throw ToolFailure("The artifact is not running.") }

    return runner
  }

  /// The address of an artifact's tab or list. The first tab is named by an empty mount, which is how the Artifacts list opens it, so
  /// the artifact opening it by id lands in the same tab.
  func address(of folder: URL, mount: String) -> MountAddress {
    let first = extensions[folder.standardizedFileURL.path]?.contents?.tabs.first?.id
    return MountAddress(artifact: LocalArtifact.id(for: folder), mount: mount == first ? "" : mount)
  }

  /// The folder an address names, nil when no artifact Theseus knows has its id.
  func folder(for address: MountAddress) -> URL? { extensions.values.first { $0.id == address.artifact }?.folder ?? localArtifacts.folder(id: address.artifact) }

  /// Whether a project window shows the artifact in `folder`: one inside the project, or one in the library.
  static func isInScope(_ folder: URL, project: URL) -> Bool {
    LocalArtifacts.isInLibrary(folder) || folder.standardizedFileURL.path.hasPrefix(project.standardizedFileURL.path + "/")
  }

  func approval(of folder: URL) -> ExtensionApproval { decisions.approval(of: folder) }

  /// Whether the user approved the app's manifest rather than Theseus writing it.
  func isShared(_ folder: URL) -> Bool { decisions.registry.artifacts[folder.standardizedFileURL.path]?.shared == true }

  /// What the running artifact was granted: what its approved manifest declares.
  func grants(of folder: URL) -> AppGrants {
    do {
      return try LocalArtifact.read(folder).manifest.grants
    } catch {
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

  /// The artifact in `folder`, registered so its addresses find it again. One that is on builds on first use and is watched for edits
  /// from then on; any other is never built. Its builds load in a runner once something shows it.
  func load(_ folder: URL) -> LoadedExtension {
    let folder = folder.standardizedFileURL

    if let loaded = extensions[folder.path] { return loaded }

    do {
      _ = try localArtifacts.open(folder)
    } catch {
      log.error("Artifact \(folder.path, privacy: .public) not registered: \(error.localizedDescription, privacy: .public)")
    }

    let loaded = LoadedExtension(build: builds.build(for: folder), name: name(of: folder))

    extensions[folder.path] = loaded
    guard approval(of: folder) == .on else { return loaded }

    return start(loaded)
  }

  @discardableResult
  private func start(_ loaded: LoadedExtension) -> LoadedExtension {
    let path = loaded.folder.path

    if stores[path] == nil {
      let watch = Task { [weak self] in
        for await _ in treeChanges(in: loaded.folder) { self?.folderChanged(path) }
      }

      stores[path] = (.init(), 0, watch)
    }

    loaded.build.observe(self) { [weak self, weak loaded] in
      guard let self, let loaded else { return }

      buildChanged(loaded)
    }
    Task {
      guard approval(of: loaded.folder) == .on else { return }

      await loaded.build.current()
    }
    buildChanged(loaded)
    return loaded
  }

  /// Gives the artifact a runner and loads its newest build there, as when a tab showing it comes on screen.
  func wake(_ loaded: LoadedExtension) {
    loaded.lastShown = .now
    guard loaded.parked else { return }

    loaded.parked = false
    buildChanged(loaded)
  }

  /// A tab or list began showing the artifact.
  func attach(_ loaded: LoadedExtension) { loaded.pages += 1 }

  /// A tab or list stopped showing the artifact. Once none has shown it for a few seconds, it gives up its runner, so its process ends.
  func detach(_ loaded: LoadedExtension) {
    loaded.pages -= 1
    guard loaded.pages == 0 else { return }

    Task { [weak self, weak loaded] in
      do {
        try await Task.sleep(for: .seconds(3))
      } catch {
        return
      }

      guard let self, let loaded, loaded.pages == 0, !loaded.parked else { return }

      park(loaded)
    }
  }

  /// Ends the artifact's process; its builds wait until something shows it again.
  private func park(_ loaded: LoadedExtension) {
    pool.release(loaded.folder)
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
    switch approval(of: loaded.folder) {
    case .on:
      return
    case .off:
      throw ToolFailure("\(loaded.name) is turned off.")
    case .crashed:
      throw ToolFailure("\(loaded.name) is off because it crashed.")
    case .unapproved:
      throw ToolFailure("\(loaded.name) waits for the user to click Open, because its artifact.json was written or changed outside Theseus.")
    }
  }

  func settle(_ loaded: LoadedExtension) async throws -> [CompilerDiagnostic] {
    try requireActive(loaded)
    wake(loaded)
    return try await loaded.settle { try self.requireActive(loaded) }
  }

  /// Sends a new build to the artifact's runner as soon as it is made; one that fails to load leaves the one before running.
  private func buildChanged(_ loaded: LoadedExtension) {
    guard approval(of: loaded.folder) == .on else { return }

    if !loaded.parked, !quitting, case .built(let dylib, let generation) = loaded.build.result, generation > loaded.requested {
      loaded.requested = generation
      Task { await send(loaded, dylib: dylib, generation: generation) }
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
    let (runner, evicted) = pool.claim(loaded.folder) { [extensions] folders in folders.min { (extensions[$0.path]?.lastShown ?? .distantPast) < (extensions[$1.path]?.lastShown ?? .distantPast) } }

    if let evicted, let other = extensions[evicted.path] {
      log.info("Artifact \(other.id, privacy: .public) gave up its runner to \(loaded.id, privacy: .public)")
      other.parked = true
      other.runnerExited()
      other.announce()
    }

    do {
      let capabilities = grants(of: loaded.folder).capabilities
      let contents = try await runner.load(folder: loaded.folder, dylib: dylib, symbol: ExtensionSources.entrySymbol, generation: generation, capabilities: capabilities) {
        guard pool.runner(of: loaded.folder) === runner, approval(of: loaded.folder) == .on else { throw CancellationError() }

        return refreshFiles(path, always: true)
      }

      guard pool.runner(of: loaded.folder) === runner else { return }

      if approval(of: loaded.folder) == .on, generation > loaded.generation {
        loaded.loaded(contents, generation: generation, name: name(of: loaded.folder))
        log.info("Artifact \(loaded.id, privacy: .public) build \(generation) loaded in runner \(runner.slot) in \(started.duration(to: .now), privacy: .public)")

        let lists = contents.lists.map { ExtensionRegistry.Mount(id: $0.id, title: $0.title, systemImage: $0.systemImage) }

        // Every artifact that loads gets a record, which lists it in Settings and keeps its sidebar lists across launches.
        if decisions.registry.artifacts[path]?.lists != lists { editRegistry { $0.artifacts[path, default: .init()].lists = lists } }
      }
    } catch {
      if error is CancellationError, loaded.requested == generation {
        loaded.requested = loaded.generation
        buildChanged(loaded)
      } else if loaded.requested == generation {
        loaded.failedToLoad(generation: generation, reason: error.localizedDescription)
      }
    }

    loaded.announce()
    revision += 1
  }

  // MARK: What runners send

  /// A line the slot's artifact logged, cut to 2,000 characters, and at most 50 lines a second.
  private func logged(_ slot: Int, _ line: String) {
    guard let folder = pool.folder(in: slot), let loaded = extensions[folder.path] else { return }

    let second = Int(Date.now.timeIntervalSince1970)

    if loaded.logBudget.second != second { loaded.logBudget = (second, 0) }

    loaded.logBudget.count += 1

    if loaded.logBudget.count == 51 { loaded.print("(More than 50 lines in a second; the rest of this second's lines were dropped.)") }

    guard loaded.logBudget.count <= 50 else { return }

    loaded.print(String(line.prefix(2000)))
  }

  private func write(_ slot: Int, _ name: String, _ data: Data, _ expected: Data?) -> (Data?, String?) {
    guard let folder = pool.folder(in: slot) else { return (nil, "This artifact is stopped.") }

    let path = folder.path
    guard let current = stores[path], let loaded = extensions[path], approval(of: loaded.folder) == .on else { return (nil, "This artifact is stopped.") }

    var failure: String?
    let others = current.snapshot.files.filter { $0.key != name }.values.reduce(0) { $0 + $1.count }

    do {
      guard data.count <= Self.fileLimit else { throw ToolFailure("it is larger than 1 MB") }
      guard others + data.count <= Self.folderLimit else { throw ToolFailure("the artifact's data files would pass 10 MB") }

      try ArtifactRoutes.saveData(name, data, replacing: expected, in: loaded.folder)
    } catch {
      failure = "\(name) not written: \(error.localizedDescription)"
      if let failure { loaded.print(failure) }
    }

    do {
      guard let files = refreshFiles(path, always: true) else { throw ToolFailure("Could not get the artifact's data files.") }

      // Other views in the runner share the same context. The numbered snapshot also protects against delayed watch updates.
      return (try JSONEncoder().encode(files), failure)
    } catch {
      return (nil, error.localizedDescription)
    }
  }

  private func answer(slot: Int, windowId: String, request: Data) async throws -> Data {
    guard let folder = pool.folder(in: slot) else { throw ToolFailure("The artifact is not running.") }
    guard request.count <= 1 << 20 else { throw ToolFailure("The request is larger than 1 MB.") }

    return try await answer(folder: folder.path, windowId: windowId, request: request)
  }

  // MARK: Artifact data

  private func refreshFiles(_ path: String, always: Bool = false) -> RunnerFiles? {
    guard let current = stores[path], let loaded = extensions[path] else { return nil }

    let snapshot = ArtifactRoutes.dataFiles(in: loaded.folder, keeping: current.snapshot)
    let changed = snapshot != current.snapshot
    guard always || changed else { return nil }

    let revision = current.revision + (changed ? 1 : 0)
    stores[path] = (snapshot, revision, current.watch)
    return RunnerFiles(revision: revision, files: snapshot.files, failures: snapshot.failures, listingFailure: snapshot.listingFailure)
  }

  /// A manifest changed outside Theseus stops the artifact until it is approved again.
  private func folderChanged(_ path: String) {
    guard let loaded = extensions[path] else { return }
    guard approval(of: loaded.folder) != .unapproved else { return stop(path) }

    sendFiles(path)
  }

  private func sendFiles(_ path: String) {
    guard let loaded = extensions[path], let runner = pool.runner(of: loaded.folder), let files = refreshFiles(path) else { return }

    runner.setFiles(folder: loaded.folder, files: files)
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
    let library = LocalArtifacts.libraryFolders().map { ExtensionEntry(folder: $0, project: nil, name: name(of: $0), state: state(of: $0)) }
    let projectEntries = projects.flatMap { project in
      recorded(in: project).filter { !LocalArtifacts.isInLibrary($0) }.map { ExtensionEntry(folder: $0, project: project, name: name(of: $0), state: state(of: $0)) }
    }

    return library + projectEntries
  }

  private func state(of folder: URL) -> ExtensionEntry.State {
    switch approval(of: folder) {
    case .unapproved: return .unapproved
    case .off: return .off
    case .crashed: return .crashed
    case .on: break
    }

    guard let loaded = extensions[folder.path] else { return .building }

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

    return recorded(in: window.project).flatMap { folder -> [ExtensionListEntry] in
      let lists = decisions.registry.artifacts[folder.path]?.lists ?? []
      guard !lists.isEmpty else { return [] }

      let name = name(of: folder)

      return lists.map { ExtensionListEntry(title: $0.title, systemImage: $0.systemImage, artifactName: name, folder: folder, address: address(of: folder, mount: $0.id)) }
    }
  }

  // MARK: On and off

  /// Turns an artifact on or off. Turning on also clears a crash. An artifact turned off gives up its runner, and its tabs and lists
  /// say it is off.
  func setEnabled(_ enabled: Bool, _ folder: URL) {
    let path = folder.standardizedFileURL.path
    let saved = editRegistry(stopping: enabled ? nil : (path, false)) { registry in
      if enabled {
        registry.artifacts[path]?.enabled = true
        registry.artifacts[path]?.crashed = false
      }
    }

    if !saved, let notice = registryNotice {
      showError(ToolFailure(notice), as: "Artifact Decision Could Not Be Saved", on: NSApp.keyWindow)
    }

    if enabled {
      if saved { start(folder) }

      return
    }

    stop(path)
  }

  private func start(_ folder: URL) {
    _ = load(folder)
    revision += 1
  }

  /// Records the manifest as one Theseus wrote or, with `shared`, one the user approved, so the artifact runs with what it declares
  /// until the manifest changes. A capability this Theseus does not know refuses it.
  func trust(_ folder: URL, shared: Bool) throws {
    let folder = folder.standardizedFileURL
    let manifest = try Data(contentsOf: LocalArtifact.manifestFile(in: folder))
    let grants = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest).grants

    guard grants.unknown.isEmpty else { throw ToolFailure("\(name(of: folder)) declares \(grants.unknown.joined(separator: ", ")), which this Theseus does not know.") }

    // A build already in a runner keeps it; the grants go ahead of the scenes that starting shows.
    pool.runner(of: folder)?.setCapabilities(folder: folder, capabilities: grants.capabilities)

    let saved = editRegistry {
      $0.artifacts[folder.path, default: .init()].manifestHash = LocalArtifact.hash(manifest)
      $0.artifacts[folder.path]?.shared = shared ? true : nil
    }

    guard saved else { throw ToolFailure(registryNotice ?? "The approval was not saved.") }

    if let slot = pool.runner(of: folder)?.slot { resendWindows(slot: slot) }

    start(folder)
  }

  /// The app's fetcher, with the hosts its approved manifest lists.
  func fetcher(for folder: URL) -> AppFetcher {
    let path = folder.standardizedFileURL.path
    let hosts = grants(of: folder).hosts

    if let held = fetchers[path], held.hosts == hosts { return held.fetcher }

    let fetcher = AppFetcher(hosts: hosts)
    fetchers[path] = (hosts, fetcher)
    return fetcher
  }

  /// Stops an app that came from a link, forgets its approval and moves its library entry, source record included, to the Trash.
  func removeLinkedApp(_ folder: URL) throws {
    let folder = folder.standardizedFileURL

    editRegistry(stopping: (folder.path, false)) { $0.artifacts[folder.path] = nil }
    extensions[folder.path] = nil
    try FileManager.default.trashItem(at: folder.deletingLastPathComponent(), resultingItemURL: nil)
    revision += 1
  }

  /// Stops the artifact's builds and ends its process.
  private func stop(_ path: String) {
    if let loaded = extensions[path] {
      loaded.build.stopObserving(self)
      park(loaded)
    }

    revision += 1
  }

  @discardableResult
  private func editRegistry(stopping stop: (path: String, crashed: Bool)? = nil, _ edit: (inout ExtensionRegistry) -> Void) -> Bool {
    let prior = extensions.mapValues { approval(of: $0.folder) }
    let saved = decisions.edit(stopping: stop, edit)

    if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }

    for (path, loaded) in extensions where prior[path] != approval(of: loaded.folder) {
      if approval(of: loaded.folder) == .on { start(loaded) } else { self.stop(path) }
    }

    revision += 1
    return saved
  }

  // MARK: Crashes

  /// A runner holds one artifact, so the one it held crashed, whatever it was doing.
  private func runnerExited(_ slot: Int) {
    guard let folder = pool.folder(in: slot) else { return }

    pool.exited(slot)
    guard !quitting, let loaded = extensions[folder.path] else { return }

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

      if response == .alertSecondButtonReturn { setEnabled(true, folder) }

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
