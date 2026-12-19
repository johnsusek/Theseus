import AppKit
import ExtensionFoundation
import TheseusCore

/// Builds native artifact folders and loads each build into the runner, the one sandboxed process all artifact code runs in. When the
/// runner exits without Theseus asking, it finds the artifact to blame, turns it off and loads the others again.
@MainActor @Observable
final class ExtensionLoader {
  @ObservationIgnored private let builds: ExtensionBuilds
  @ObservationIgnored private let localArtifacts: LocalArtifacts
  @ObservationIgnored private let decisions = ExtensionDecisions(store: ExtensionStore(folder: LocalArtifacts.library))
  @ObservationIgnored private(set) lazy var runner = ExtensionRunner(onLog: { [unowned self] folder, line in extensions[folder]?.print(line) }, onWrite: { [unowned self] folder, name, data, expected in write(folder, name, data, expected) }, onRequest: { [unowned self] folder, window, request in try await answer(folder: folder, windowId: window, request: request) }, onConnect: { [unowned self] in resendWindows() }, onExit: { [unowned self] in runnerExited() })
  /// Started artifacts by folder path, each with the data files the runner last got, and the watch that sends it changed ones.
  @ObservationIgnored private var stores: [String: (snapshot: ArtifactRoutes.Snapshot, revision: Int, watch: Task<Void, Never>)] = [:]
  /// The windows whose state the runner mirrors for artifacts' contexts.
  @ObservationIgnored var mirrors: [ExtensionWindowMirror] = []
  /// Every artifact met in this launch, by folder path; only those that are on build.
  @ObservationIgnored private var extensions: [String: LoadedExtension] = [:]
  /// The open project windows.
  @ObservationIgnored private var windows: [ProjectWindowController] = []
  /// The builds loaded in the running runner, folder paths by uppercase image UUID, to match its crash report against.
  @ObservationIgnored private var images: [String: String] = [:]
  @ObservationIgnored private var dylibs: [String: String] = [:]
  @ObservationIgnored private var loading: [Int: String] = [:]
  @ObservationIgnored private var epoch = 0
  @ObservationIgnored private var recovering = false
  @ObservationIgnored private var probes: [String] = []
  @ObservationIgnored private var probing: String?
  @ObservationIgnored private var recovery = ExtensionRecovery()
  private(set) var runnerStopped = false
  static let runnerStoppedReason = "The artifact runner quit repeatedly. Click Restart to try again."
  @ObservationIgnored private var quitting = false
  /// Folders turned off for a crash whose notice no window has shown yet.
  @ObservationIgnored private var unnoticed: [String] = []
  /// Changes with any artifact's state, build or windows, so the lists that show artifacts follow.
  private(set) var revision = 0

  init(localArtifacts: LocalArtifacts) {
    let bundle = Bundle.main.bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
    let sdk = ExtensionSDK(modules: bundle.appending(path: "Resources/ExtensionSDK", directoryHint: .isDirectory), frameworks: bundle.appending(path: "Frameworks", directoryHint: .isDirectory))

    self.localArtifacts = localArtifacts
    // The runner's sandbox reads builds from this folder only.
    builds = ExtensionBuilds(sdk: sdk, directory: URL.cachesDirectory.appending(path: "net.johnsolo.Theseus/Extensions", directoryHint: .isDirectory))

    if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }
  }

  /// The runner an artifact's tab shows a scene of, known once the runner has started.
  var runnerIdentity: AppExtensionIdentity? { runner.identity }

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

  func loadedExtension(at path: String) -> LoadedExtension? { extensions[path] }

  var runnerIsConnected: Bool { runner.isConnected }

  func sendWindow(_ id: String, _ snapshot: Data?) { runner.setWindow(id: id, snapshot: snapshot) }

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
  /// from then on; any other is never built.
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

  var registryNotice: String? {
    _ = revision
    return decisions.notice
  }

  func requireActive(_ loaded: LoadedExtension) throws {
    switch approval(of: loaded.folder) {
    case .on:
      if runnerStopped { throw ToolFailure(Self.runnerStoppedReason) }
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
    return try await loaded.settle { try self.requireActive(loaded) }
  }

  /// Sends a new build to the runner as soon as it is made; one that fails to load leaves the one before running.
  private func buildChanged(_ loaded: LoadedExtension) {
    guard approval(of: loaded.folder) == .on else { return }

    if !runnerStopped, !recovering, (probing == nil || probing == loaded.folder.path),
       case .built(let dylib, let generation) = loaded.build.result, generation > loaded.requested,
       probing == nil || loaded.requested == 0 {
      let epoch = epoch
      loaded.requested = generation
      Task { await send(loaded, dylib: dylib, generation: generation, epoch: epoch) }
    }

    loaded.announce()
    revision += 1
  }

  private func send(_ loaded: LoadedExtension, dylib: URL, generation: Int, epoch: Int) async {
    guard epoch == self.epoch else { return }
    guard approval(of: loaded.folder) == .on else {
      if loaded.requested == generation { loaded.requested = loaded.generation }

      return
    }

    let path = loaded.folder.path
    let started = ContinuousClock.now
    loading[generation] = path
    dylibs[dylib.resolvingSymlinksInPath().path] = path

    do {
      let capabilities = try LocalArtifact.read(loaded.folder).manifest.grants.capabilities
      let contents = try await runner.load(folder: loaded.folder, dylib: dylib, symbol: ExtensionSources.entrySymbol, generation: generation, capabilities: capabilities) {
        guard epoch == self.epoch, approval(of: loaded.folder) == .on else { throw CancellationError() }

        return refreshFiles(path, always: true)
      }

      guard epoch == self.epoch else { return }

      if approval(of: loaded.folder) == .on, generation > loaded.generation {
        loaded.loaded(contents, generation: generation, name: name(of: loaded.folder))
        log.info("Artifact \(loaded.id, privacy: .public) build \(generation) loaded in \(started.duration(to: .now), privacy: .public)")

        if let image = contents.image { images[image.uppercased()] = path }

        let lists = contents.lists.map { ExtensionRegistry.Mount(id: $0.id, title: $0.title, systemImage: $0.systemImage) }

        // Every artifact that loads gets a record, which lists it in Settings and keeps its sidebar lists across launches.
        if decisions.registry.artifacts[path]?.lists != lists { editRegistry { $0.artifacts[path, default: .init()].lists = lists } }
      }
    } catch {
      guard epoch == self.epoch else { return }

      if error is CancellationError, loaded.requested == generation {
        loaded.requested = loaded.generation
        buildChanged(loaded)
      } else if loaded.requested == generation {
        loaded.failedToLoad(generation: generation, reason: error.localizedDescription)
      }
    }

    loaded.announce()
    revision += 1

    do {
      try await Task.sleep(for: .seconds(2))
    } catch {
      return
    }

    guard epoch == self.epoch else { return }

    loading[generation] = nil

    if probing == path {
      probing = nil

      // Give the next suspect an empty process.
      if !probes.isEmpty {
        runner.stop()
        resetLoaded()
      }

      beginRecovery()
    }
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
    guard let loaded = extensions[path], let files = refreshFiles(path) else { return }

    runner.setFiles(folder: loaded.folder, files: files)
  }

  private func write(_ path: String, _ name: String, _ data: Data, _ expected: Data?) -> (Data?, String?) {
    guard stores[path] != nil, let loaded = extensions[path], approval(of: loaded.folder) == .on else { return (nil, "This artifact is stopped.") }

    var failure: String?

    do {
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

  // MARK: Windows

  /// The first time a project window comes to the front it loads the artifacts in its scope that declared sidebar lists, so their
  /// segments run; every time, it shows any crash notice waiting for one of them. Restored windows and new ones both pass here, and a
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

  /// Turns an artifact on or off. Turning on also clears a crash. An artifact turned off stays loaded in the runner, but its tabs and
  /// lists show no scene and say it is off.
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

  /// Records the manifest as one Theseus wrote or the user approved, so the artifact runs with what it declares until the manifest
  /// changes. A capability this Theseus does not know refuses it.
  func trust(_ folder: URL) throws {
    let folder = folder.standardizedFileURL
    let manifest = try Data(contentsOf: LocalArtifact.manifestFile(in: folder))
    let grants = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest).grants

    guard grants.unknown.isEmpty else { throw ToolFailure("\(name(of: folder)) declares \(grants.unknown.joined(separator: ", ")), which this Theseus does not know.") }

    // A build already in the runner keeps it; the grants go ahead of the scenes that starting shows.
    runner.setCapabilities(folder: folder, capabilities: grants.capabilities)

    guard editRegistry({ $0.artifacts[folder.path, default: .init()].manifestHash = LocalArtifact.hash(manifest) }) else { throw ToolFailure(registryNotice ?? "The approval was not saved.") }

    start(folder)
  }

  private func stop(_ path: String) {
    if let loaded = extensions[path] {
      loaded.build.stopObserving(self)
      runner.stopTasks(folder: loaded.folder)
      loaded.announce()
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

  private func resetLoaded() {
    epoch += 1
    loading = [:]
    images = [:]
    dylibs = [:]
    probing = nil

    for loaded in extensions.values {
      loaded.runnerExited()
      loaded.announce()
    }

    revision += 1
  }

  private func runnerExited() {
    guard !quitting else { return }

    let suspects = Set(loading.values)
    let images = images
    let dylibs = dylibs
    let startedAt = runner.startedAt
    let uptime = runner.startedUptime.duration(to: .now)
    let isolated = probing
    let isolatedWasLoading = isolated.flatMap { extensions[$0] }.map { $0.contents == nil && $0.failure == nil } == true

    recovering = true
    resetLoaded()

    Task {
      let blamed = await Self.blame(images: images, dylibs: dylibs, since: startedAt)

      if blamed.count == 1, let path = blamed.first {
        markCrashed(path)
      } else if let isolated, isolatedWasLoading, blamed.isEmpty {
        markCrashed(isolated)
      } else if isolated == nil {
        probes = (blamed.isEmpty ? suspects : blamed).sorted()
      }

      let identified = blamed.count == 1 || (isolated != nil && isolatedWasLoading && blamed.isEmpty)
      runnerStopped = recovery.recordExit(uptime: uptime, identified: identified)
      recovering = false
      beginRecovery()
    }
  }

  private func beginRecovery() {
    guard !quitting else { return }

    if runnerStopped {
      probes = []
      log.error("\(Self.runnerStoppedReason, privacy: .public)")

      for loaded in extensions.values { loaded.announce() }

      revision += 1
      return
    }

    while !probes.isEmpty {
      let path = probes.removeFirst()
      guard let loaded = extensions[path], approval(of: loaded.folder) == .on, case .built = loaded.build.result else { continue }

      probing = path
      buildChanged(loaded)
      return
    }

    for loaded in extensions.values where approval(of: loaded.folder) == .on { buildChanged(loaded) }
  }

  func retryRunner() {
    guard runnerStopped else { return }

    recovery = ExtensionRecovery()
    runnerStopped = false
    beginRecovery()
  }

  /// A report may arrive after ExtensionKit's exit callback. Match both images that finished loading and images still initializing.
  private static func blame(images: [String: String], dylibs: [String: String], since date: Date) async -> Set<String> {
    let reports = URL.libraryDirectory.appending(path: "Logs/DiagnosticReports", directoryHint: .isDirectory)

    for _ in 0..<20 {
      if let report = CrashReport.newest(in: reports, process: "TheseusRunner", since: date) {
        return CrashReport.crashedExtensions(in: report, images: images, dylibs: dylibs)
      }

      do {
        try await Task.sleep(for: .milliseconds(500))
      } catch {
        return []
      }
    }

    return []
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

  /// Theseus is quitting, which ends the runner too, and that is no crash.
  func quit() { quitting = true }
}

/// A native artifact as the Extensions menu and Settings list it.
struct ExtensionEntry: Identifiable {
  enum State {
    case unapproved, off, crashed, building, buildFailed, running

    var title: String {
      switch self {
      case .unapproved: String(localized: .extensionStateUnapproved)
      case .off: String(localized: .extensionStateOff)
      case .crashed: String(localized: .extensionStateCrashed)
      case .building: String(localized: .extensionStateBuilding)
      case .buildFailed: String(localized: .extensionBuildFailed)
      case .running: String(localized: .extensionStateRunning)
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
