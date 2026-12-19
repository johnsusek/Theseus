import AppKit
import ExtensionFoundation
import TheseusCore

/// Builds the approved extension folders and loads each build into the runner, the one sandboxed process all extension code runs
/// in. When the runner exits without Theseus asking, it finds the extension to blame, turns it off and loads the others again.
@MainActor @Observable
final class ExtensionLoader {
  @ObservationIgnored private let builds: ExtensionBuilds
  @ObservationIgnored private let decisions = ExtensionDecisions(store: ExtensionStore(folder: appFolder))
  @ObservationIgnored private(set) lazy var runner = ExtensionRunner(onLog: { [unowned self] folder, line in extensions[folder]?.print(line) }, onWrite: { [unowned self] folder, name, data, expected in write(folder, name, data, expected) }, onRequest: { [unowned self] folder, window, request in try await answer(folder: folder, windowId: window, request: request) }, onConnect: { [unowned self] in resendWindows() }, onExit: { [unowned self] in runnerExited() })
  /// Started extensions and native artifacts by folder path, each with the data files the runner last got, and the watch that sends
  /// it changed ones. An extension's data files are in its `data/` folder, a native artifact's at the top of its folder.
  @ObservationIgnored private var stores: [String: (snapshot: ArtifactRoutes.Snapshot, revision: Int, watch: Task<Void, Never>)] = [:]
  /// The windows whose state the runner mirrors for extensions' contexts.
  @ObservationIgnored var mirrors: [ExtensionWindowMirror] = []
  /// Native artifacts whose code crashed the runner. Each stays stopped until the user or Claude restarts it.
  @ObservationIgnored private var crashedArtifacts: Set<String> = []
  /// Every extension met in this launch, by folder path; only approved ones build.
  @ObservationIgnored private var extensions: [String: LoadedExtension] = [:]
  /// The open project windows, each loading the extensions in its scope.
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
  static let runnerStoppedReason = "The extension runner quit repeatedly. Click Restart to try again."
  @ObservationIgnored private var quitting = false
  /// Folders turned off for a crash whose notice no window has shown yet.
  @ObservationIgnored private var unnoticed: [String] = []
  /// Changes with any extension's approval, build or windows, so the lists that show extensions follow.
  private(set) var revision = 0

  init() {
    let bundle = Bundle.main.bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
    let sdk = ExtensionSDK(modules: bundle.appending(path: "Resources/ExtensionSDK", directoryHint: .isDirectory), frameworks: bundle.appending(path: "Frameworks", directoryHint: .isDirectory))

    // The runner's sandbox reads builds from this folder only.
    builds = ExtensionBuilds(sdk: sdk, directory: URL.cachesDirectory.appending(path: "net.johnsolo.Theseus/Extensions", directoryHint: .isDirectory))

    if let notice = decisions.notice { log.error("\(notice, privacy: .public)") }
  }

  /// The runner an extension's tab shows a scene of, known once the runner has started.
  var runnerIdentity: AppExtensionIdentity? { runner.identity }

  /// The folder of a project's extensions.
  static func projectFolder(_ project: URL) -> URL { project.appending(path: ".claude/extensions", directoryHint: .isDirectory) }

  /// The folder of the extensions every project window loads.
  static let appFolder = URL.applicationSupportDirectory.appending(path: "Theseus/Extensions", directoryHint: .isDirectory)

  static func address(folder: URL, tab: String) -> ExtensionAddress {
    let scope: ExtensionAddress.Scope = folder.standardizedFileURL.deletingLastPathComponent().path == appFolder.standardizedFileURL.path ? .app : .project
    return ExtensionAddress(scope: scope, id: folder.lastPathComponent, tab: tab)
  }

  static func folder(for address: ExtensionAddress, in project: URL) -> URL {
    let parent = address.scope == .app ? appFolder : projectFolder(project)
    return parent.appending(path: address.id, directoryHint: .isDirectory)
  }

  /// Whether a folder is one of the places extensions are found, which are the only ones loaded.
  static func isExtensionFolder(_ folder: URL, project: URL) -> Bool {
    let parent = folder.standardizedFileURL.deletingLastPathComponent().path

    return [projectFolder(project), appFolder].contains { $0.standardizedFileURL.path == parent }
  }

  /// The extension folders a project window loads: its project's, then the app-wide ones.
  private static func scope(_ project: URL) -> [URL] { ExtensionSources.folders(in: projectFolder(project)) + ExtensionSources.folders(in: appFolder) }

  /// A native artifact needs no approval, since the runner keeps it from the user's files and the network.
  func approval(of folder: URL) -> ExtensionApproval {
    let path = folder.standardizedFileURL.path
    guard isArtifact(path) else { return decisions.approval(of: folder) }

    return crashedArtifacts.contains(path) ? .crashed : .on
  }

  private func isArtifact(_ path: String) -> Bool { extensions[path]?.build.kind == .artifact }

  func loadedExtension(at path: String) -> LoadedExtension? { extensions[path] }

  var runnerIsConnected: Bool { runner.isConnected }

  func sendWindow(_ id: String, _ snapshot: Data?) { runner.setWindow(id: id, snapshot: snapshot) }

  /// The name `Main` gave when the extension last loaded, or its folder's before it ever has.
  func name(of folder: URL) -> String { decisions.registry.extensions[folder.standardizedFileURL.path]?.name ?? folder.lastPathComponent }

  // MARK: Loading

  /// The extension in `folder`. One that is on builds on first use and is watched for edits from then on; any other is never built.
  func load(_ folder: URL) -> LoadedExtension {
    let folder = folder.standardizedFileURL
    let loaded = extensions[folder.path] ?? LoadedExtension(build: builds.build(for: folder))

    extensions[folder.path] = loaded
    guard approval(of: folder) == .on else { return loaded }

    return start(loaded)
  }

  /// The native artifact in `folder`, built on first use and watched for edits and data changes from then on.
  func loadArtifact(_ folder: URL) -> LoadedExtension {
    let folder = folder.standardizedFileURL
    let path = folder.path

    if let loaded = extensions[path] { return loaded }

    let loaded = LoadedExtension(build: builds.build(for: folder, kind: .artifact))

    extensions[path] = loaded
    return start(loaded)
  }

  /// Clears a native artifact's crash and loads its newest build again.
  func restartArtifact(_ folder: URL) {
    let path = folder.standardizedFileURL.path
    guard crashedArtifacts.remove(path) != nil, let loaded = extensions[path] else { return }

    start(loaded)
  }

  @discardableResult
  private func start(_ loaded: LoadedExtension) -> LoadedExtension {
    let path = loaded.folder.path

    if stores[path] == nil {
      let folder = Self.dataFolder(of: loaded)
      let watch = Task { [weak self] in
        for await _ in treeChanges(in: loaded.folder, matching: folder) { self?.sendFiles(path) }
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
    case .needsApproval:
      throw ToolFailure(registryNotice ?? "\(loaded.id) needs approval.")
    case .off:
      throw ToolFailure("\(loaded.id) is turned off.")
    case .crashed:
      throw ToolFailure("\(loaded.id) is off because it crashed.")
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
      let contents = try await runner.load(folder: loaded.folder, dylib: dylib, symbol: ExtensionSources.entrySymbol, generation: generation) {
        guard epoch == self.epoch, approval(of: loaded.folder) == .on else { throw CancellationError() }

        return refreshFiles(path, always: true)
      }

      guard epoch == self.epoch else { return }

      if approval(of: loaded.folder) == .on, generation > loaded.generation {
        loaded.loaded(contents, generation: generation)
        log.info("Extension \(loaded.id, privacy: .public) build \(generation) loaded in \(started.duration(to: .now), privacy: .public)")

        if let image = contents.image { images[image.uppercased()] = path }

        if let entry = decisions.registry.extensions[path], entry.name != contents.name {
          editRegistry { $0.extensions[path]?.name = contents.name }
        }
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

  /// Where an extension keeps its stored values, which it may not have made yet: `data/`, or a native artifact's own folder.
  private static func dataFolder(of loaded: LoadedExtension) -> URL {
    loaded.build.kind == .artifact ? loaded.folder : loaded.folder.appending(path: "data", directoryHint: .isDirectory)
  }

  private func refreshFiles(_ path: String, always: Bool = false) -> RunnerFiles? {
    guard let current = stores[path], let loaded = extensions[path] else { return nil }

    let folder = Self.dataFolder(of: loaded)
    let snapshot = loaded.build.kind == .extension && !FileManager.default.fileExists(atPath: folder.path) ? ArtifactRoutes.Snapshot() : ArtifactRoutes.dataFiles(in: folder, keeping: current.snapshot)
    let changed = snapshot != current.snapshot
    guard always || changed else { return nil }

    let revision = current.revision + (changed ? 1 : 0)
    stores[path] = (snapshot, revision, current.watch)
    return RunnerFiles(revision: revision, files: snapshot.files, failures: snapshot.failures, listingFailure: snapshot.listingFailure)
  }

  private func sendFiles(_ path: String) {
    guard let loaded = extensions[path], let files = refreshFiles(path) else { return }

    runner.setFiles(folder: loaded.folder, files: files)
  }

  private func write(_ path: String, _ name: String, _ data: Data, _ expected: Data?) -> (Data?, String?) {
    guard stores[path] != nil, let loaded = extensions[path], approval(of: loaded.folder) == .on else {
      return (nil, "This \(extensions[path]?.noun ?? "extension") is stopped.")
    }

    var failure: String?

    do {
      let folder = Self.dataFolder(of: loaded)

      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try ArtifactRoutes.saveData(name, data, replacing: expected, in: folder)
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

  /// The first time a project window comes to the front it loads the extensions in its scope that are on; every time, it shows any
  /// crash notice waiting for one of them. Restored windows and new ones both pass here, and a window hidden at launch loads nothing.
  func windowBecameMain(_ window: ProjectWindowController) {
    if !windows.contains(where: { $0 === window }) {
      windows.append(window)

      for folder in Self.scope(window.project) where approval(of: folder) == .on { _ = load(folder) }

      revision += 1
    }

    showNotice(in: window)
  }

  func closeWindow(_ window: ProjectWindowController) {
    windows.removeAll { $0 === window }
    forgetWindow(window)
    revision += 1
  }

  /// The projects of the open windows, each once.
  var projects: [URL] {
    _ = revision
    var seen = Set<String>()

    return windows.map(\.project).filter { seen.insert($0.standardizedFileURL.path).inserted }
  }

  /// The app-wide extensions, then those of each project, sorted by folder name within each.
  func entries(in projects: [URL]) -> [ExtensionEntry] {
    _ = revision
    let places = [(project: URL?.none, parent: Self.appFolder)] + projects.map { (project: URL?.some($0), parent: Self.projectFolder($0)) }

    return places.flatMap { place in
      ExtensionSources.folders(in: place.parent).map { folder in ExtensionEntry(folder: folder, project: place.project, name: name(of: folder), state: state(of: folder)) }
    }
  }

  private func state(of folder: URL) -> ExtensionEntry.State {
    switch approval(of: folder) {
    case .needsApproval: return .needsApproval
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

  /// The Viewer tabs of the running extensions in the window's scope.
  func viewerTabs(in window: ProjectWindowController) -> [ExtensionTabEntry] {
    _ = revision
    guard windows.contains(where: { $0 === window }) else { return [] }

    return Self.scope(window.project).flatMap { folder -> [ExtensionTabEntry] in
      guard approval(of: folder) == .on, let loaded = extensions[folder.path], let contents = loaded.contents else { return [] }

      return contents.tabs.map { ExtensionTabEntry(title: $0.title, extensionName: contents.name, address: Self.address(folder: loaded.folder, tab: $0.id)) }
    }
  }

  /// The sidebar lists of the extensions in the window's scope. One turned off or crashed keeps the lists it last declared, which then
  /// say why it stopped.
  func sidebarLists(in window: ProjectWindowController) -> [ExtensionListEntry] {
    _ = revision
    guard windows.contains(where: { $0 === window }) else { return [] }

    return Self.scope(window.project).flatMap { folder -> [ExtensionListEntry] in
      guard let loaded = extensions[folder.path], loaded.build.kind == .extension else { return [] }

      let name = name(of: loaded.folder)

      return loaded.lists.map { ExtensionListEntry(title: $0.title, systemImage: $0.systemImage, extensionName: name, folder: loaded.folder, address: Self.address(folder: loaded.folder, tab: $0.id)) }
    }
  }

  // MARK: Approval

  /// Asks in a sheet on `window` to load the extension in `folder`. Approving it builds and loads it. It has never been built, so the
  /// sheet names its folder.
  func askToApprove(_ folder: URL, on window: NSWindow) async throws -> Bool {
    let alert = NSAlert()

    alert.messageText = String(localized: .extensionApproveTitle(name: folder.lastPathComponent))
    alert.informativeText = String(localized: .extensionApproveText)
    alert.addButton(withTitle: String(localized: .extensionApproveConfirm))
    alert.addButton(withTitle: String(localized: .commonCancel))
    guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return false }

    let path = folder.standardizedFileURL.path
    guard editRegistry({ registry in
      if registry.extensions[path] == nil { registry.extensions[path] = ExtensionRegistry.Entry(approvedAt: .now) }
    }) else { throw ToolFailure(registryNotice ?? "The extension approval could not be saved.") }

    guard approval(of: folder) == .on else { throw ToolFailure("\(name(of: folder)) is turned off.") }

    start(folder)
    return true
  }

  /// Turns an approved extension on or off. Turning on also clears a crash. An extension turned off stays loaded in the runner, but
  /// its tabs show no scene and say it is off.
  func setEnabled(_ enabled: Bool, _ folder: URL) {
    let path = folder.standardizedFileURL.path
    let saved = editRegistry(stopping: enabled ? nil : (path, false)) { registry in
      if enabled {
        registry.extensions[path]?.enabled = true
        registry.extensions[path]?.crashed = false
      }
    }

    if !saved, let notice = registryNotice {
      showError(ToolFailure(notice), as: "Extension Decision Could Not Be Saved", on: NSApp.keyWindow)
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
    // A native artifact's tab says it crashed and offers to restart it, with no sheet.
    if isArtifact(path) {
      crashedArtifacts.insert(path)
      extensions[path]?.announce()
      revision += 1
      return
    }

    guard decisions.registry.extensions[path] != nil else { return }

    editRegistry(stopping: (path, true)) { _ in }
    stop(path)

    if !unnoticed.contains(path) { unnoticed.append(path) }

    for window in windows { showNotice(in: window) }
  }

  /// Shows the first unshown crash notice for an extension in the window's scope, then the next once it closes.
  private func showNotice(in window: ProjectWindowController) {
    guard let path = unnoticed.first(where: { Self.isExtensionFolder(URL(filePath: $0), project: window.project) }), let sheetWindow = window.window else { return }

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

/// An extension folder as the Extensions menu and Settings list it.
struct ExtensionEntry: Identifiable {
  enum State {
    case needsApproval, off, crashed, building, buildFailed, running

    var title: String {
      switch self {
      case .needsApproval: String(localized: .extensionStateNeedsApproval)
      case .off: String(localized: .extensionStateOff)
      case .crashed: String(localized: .extensionStateCrashed)
      case .building: String(localized: .extensionStateBuilding)
      case .buildFailed: String(localized: .extensionBuildFailed)
      case .running: String(localized: .extensionStateRunning)
      }
    }
  }

  let folder: URL
  /// The project whose folder holds it, nil for an app-wide one.
  let project: URL?
  let name: String
  let state: State

  var id: String { folder.path }
}

/// A Viewer tab of a running extension, as the Artifacts list shows it.
struct ExtensionTabEntry: Equatable {
  let title: String
  let extensionName: String
  let address: ExtensionAddress
}

/// A sidebar list of an extension in a window's scope. Its address names the list in place of a tab and keys its segment.
struct ExtensionListEntry: Hashable {
  let title: String
  let systemImage: String
  let extensionName: String
  let folder: URL
  let address: ExtensionAddress
}
