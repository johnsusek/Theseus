import AppKit
import ExtensionFoundation
import TheseusCore

/// Builds the approved extension folders and loads each build into the runner, the one sandboxed process all extension code runs
/// in. When the runner exits without Theseus asking, it finds the extension to blame, turns it off and loads the others again.
@MainActor @Observable
final class ExtensionLoader {
  @ObservationIgnored private let builds: ExtensionBuilds
  @ObservationIgnored private let store = ExtensionStore(folder: appFolder)
  @ObservationIgnored private var registry = ExtensionRegistry()
  @ObservationIgnored private lazy var runner = ExtensionRunner(onLog: { [unowned self] folder, line in extensions[folder]?.print(line) }, onWrite: { [unowned self] folder, name, data in write(folder, name, data) }, onExit: { [unowned self] in runnerExited() })
  /// Native artifacts by folder path, each with the data files the runner last got, and the watch that sends it changed ones. They
  /// need no approval, since the runner keeps them from the user's files and the network.
  @ObservationIgnored private var artifacts: [String: (files: [String: Data], watch: Task<Void, Never>)] = [:]
  /// Native artifacts whose code crashed the runner. Each stays stopped until the user or Claude restarts it.
  @ObservationIgnored private var crashedArtifacts: Set<String> = []
  /// Every extension met in this launch, by folder path; only approved ones build.
  @ObservationIgnored private var extensions: [String: LoadedExtension] = [:]
  /// The open project windows, each loading the extensions in its scope.
  @ObservationIgnored private var windows: [ProjectWindowController] = []
  /// The builds loaded in the running runner, folder paths by uppercase image UUID, to match its crash report against.
  @ObservationIgnored private var images: [String: String] = [:]
  /// The folders being loaded now and for two seconds after, whose first views draw in that time. A crash then blames them.
  @ObservationIgnored private var loading: [String] = []
  /// Runner exits in a row that blamed no extension. Past a few the runner is not started again, so a crash at its own start cannot
  /// repeat forever.
  @ObservationIgnored private var unexplainedExits = 0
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

    do {
      registry = try store.readRegistry()
    } catch {
      log.error("Extension registry not read: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// The runner an extension's tab shows a scene of, known once the runner has started.
  var runnerIdentity: AppExtensionIdentity? { runner.identity }

  /// The folder of a project's extensions.
  static func projectFolder(_ project: URL) -> URL { project.appending(path: ".claude/extensions", directoryHint: .isDirectory) }

  /// The folder of the extensions every project window loads.
  static let appFolder = URL.applicationSupportDirectory.appending(path: "Theseus/Extensions", directoryHint: .isDirectory)

  /// The folder an extension id names for a project: the project's own first, then the app-wide one.
  static func folder(id: String, project: URL) -> URL? {
    [projectFolder(project), appFolder].map { $0.appending(path: id, directoryHint: .isDirectory) }.first { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// Whether a folder is one of the places extensions are found, which are the only ones loaded.
  static func isExtensionFolder(_ folder: URL, project: URL) -> Bool {
    let parent = folder.standardizedFileURL.deletingLastPathComponent().path

    return [projectFolder(project), appFolder].contains { $0.standardizedFileURL.path == parent }
  }

  /// The extension folders a project window loads: its project's, then the app-wide ones.
  private static func scope(_ project: URL) -> [URL] { ExtensionSources.folders(in: projectFolder(project)) + ExtensionSources.folders(in: appFolder) }

  func approval(of folder: URL) -> ExtensionApproval {
    let path = folder.standardizedFileURL.path
    guard artifacts[path] != nil else { return registry.approval(of: folder) }

    return crashedArtifacts.contains(path) ? .crashed : .on
  }

  /// The name `Main` gave when the extension last loaded, or its folder's before it ever has.
  func name(of folder: URL) -> String { registry.extensions[folder.standardizedFileURL.path]?.name ?? folder.lastPathComponent }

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
    let watch = Task { [weak self] in
      for await _ in treeChanges(in: folder) { self?.sendFiles(path) }
    }

    extensions[path] = loaded
    artifacts[path] = ([:], watch)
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
    loaded.build.observe(self) { [weak self, weak loaded] in
      guard let self, let loaded else { return }

      buildChanged(loaded)
    }
    Task { await loaded.build.current() }
    buildChanged(loaded)
    return loaded
  }

  /// Sends a new build to the runner as soon as it is made; one that fails to load leaves the one before running.
  private func buildChanged(_ loaded: LoadedExtension) {
    guard approval(of: loaded.folder) == .on else { return }

    if case .built(let dylib, let generation) = loaded.build.result, generation > loaded.requested {
      loaded.requested = generation
      Task { await send(loaded, dylib: dylib, generation: generation) }
    }

    loaded.announce()
    revision += 1
  }

  private func send(_ loaded: LoadedExtension, dylib: URL, generation: Int) async {
    let path = loaded.folder.path
    let started = ContinuousClock.now

    loading.append(path)

    let files = artifacts[path].map { _ in ArtifactRoutes.dataFiles(in: loaded.folder) }

    if let files { artifacts[path]?.files = files }

    do {
      let contents = try await runner.load(folder: loaded.folder, dylib: dylib, symbol: ExtensionSources.entrySymbol, generation: generation, files: files)

      // A build sent before the runner last exited belongs to that runner.
      guard loaded.requested >= generation, generation > loaded.generation else { return finishLoading(path) }

      loaded.loaded(contents, generation: generation)
      unexplainedExits = 0
      log.info("Extension \(loaded.id, privacy: .public) build \(generation) loaded in \(started.duration(to: .now), privacy: .public)")

      if let image = contents.image { images[image.uppercased()] = path }

      if let entry = registry.extensions[path], entry.name != contents.name { editRegistry { $0.extensions[path]?.name = contents.name } }
    } catch {
      if loaded.requested >= generation { loaded.failedToLoad(generation: generation, reason: String(describing: error)) }
    }

    loaded.announce()
    revision += 1

    Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(2))
      } catch {
        return
      }

      self?.finishLoading(path)
    }
  }

  private func finishLoading(_ path: String) {
    if let index = loading.firstIndex(of: path) { loading.remove(at: index) }
  }

  // MARK: Artifact data

  /// Sends a native artifact's data files when they differ from what the runner last got, as after an edit from outside. Its own
  /// writes are on disk by the time this reads, so they are not sent back.
  private func sendFiles(_ path: String) {
    guard let known = artifacts[path]?.files, let loaded = extensions[path], loaded.contents != nil else { return }

    let files = ArtifactRoutes.dataFiles(in: loaded.folder)
    guard files != known else { return }

    artifacts[path]?.files = files
    runner.setFiles(folder: loaded.folder, files: files)
  }

  /// Writes a data file a native artifact set. Only a loaded artifact writes, only JSON, and only at the top of its own folder.
  private func write(_ path: String, _ name: String, _ data: Data) {
    guard artifacts[path] != nil, let loaded = extensions[path] else { return log.error("Data write refused for \(path, privacy: .public), which is no native artifact") }

    do {
      try ArtifactRoutes.writeData(name, data, in: loaded.folder)
      artifacts[path]?.files[name] = data
    } catch {
      loaded.print("\(name) not written: \(error.localizedDescription)")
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

      return contents.tabs.map { ExtensionTabEntry(title: $0.title, extensionName: contents.name, address: ExtensionAddress(id: loaded.id, tab: $0.id)) }
    }
  }

  // MARK: Approval

  /// Asks in a sheet on `window` to load the extension in `folder`. Approving it builds and loads it. It has never been built, so the
  /// sheet names its folder.
  func askToApprove(_ folder: URL, on window: NSWindow) async -> Bool {
    let alert = NSAlert()

    alert.messageText = String(localized: .extensionApproveTitle(name: folder.lastPathComponent))
    alert.informativeText = String(localized: .extensionApproveText)
    alert.addButton(withTitle: String(localized: .extensionApproveConfirm))
    alert.addButton(withTitle: String(localized: .commonCancel))
    guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return false }

    editRegistry { $0.extensions[folder.standardizedFileURL.path] = ExtensionRegistry.Entry(approvedAt: .now) }
    start(folder)
    return true
  }

  /// Turns an approved extension on or off. Turning on also clears a crash. An extension turned off stays loaded in the runner, but
  /// its tabs show no scene and say it is off.
  func setEnabled(_ enabled: Bool, _ folder: URL) {
    let path = folder.standardizedFileURL.path
    guard registry.extensions[path] != nil else { return }

    editRegistry { registry in
      registry.extensions[path]?.enabled = enabled

      if enabled { registry.extensions[path]?.crashed = false }
    }

    if enabled { return start(folder) }

    stop(path)
  }

  private func start(_ folder: URL) {
    _ = load(folder)
    revision += 1
  }

  private func stop(_ path: String) {
    if let loaded = extensions[path] {
      loaded.build.stopObserving(self)
      loaded.announce()
    }

    revision += 1
  }

  private func editRegistry(_ edit: (inout ExtensionRegistry) -> Void) {
    edit(&registry)

    do {
      try store.writeRegistry(registry)
    } catch {
      log.error("Extension registry not saved: \(error.localizedDescription, privacy: .public)")
    }

    revision += 1
  }

  // MARK: Crashes

  /// The runner exited. An extension loading then is to blame; otherwise the runner's crash report names the build with code on the
  /// crashed thread. Either way the blamed ones are turned off and the rest load in a new runner.
  private func runnerExited() {
    guard !quitting else { return }

    let suspects = loading
    let images = images
    let startedAt = runner.startedAt

    log.error("The extension runner exited; loading then: \(suspects, privacy: .public)")
    loading = []
    self.images = [:]

    for loaded in extensions.values {
      loaded.runnerExited()
      loaded.announce()
    }

    revision += 1

    Task {
      let blamed = suspects.isEmpty ? await Self.blame(images: images, since: startedAt) : Set(suspects)

      for path in blamed { markCrashed(path) }

      unexplainedExits = blamed.isEmpty ? unexplainedExits + 1 : 0
      guard unexplainedExits < 3 else { return log.error("The extension runner exited three times with no extension to blame, so it stays stopped") }

      for loaded in extensions.values where approval(of: loaded.folder) == .on { buildChanged(loaded) }
    }
  }

  /// The folders whose builds have code on the crashed thread of the runner's newest crash report, which can take a few seconds to
  /// be written. None when no report comes, as when the runner quit rather than crashed.
  private static func blame(images: [String: String], since date: Date) async -> Set<String> {
    let reports = URL.libraryDirectory.appending(path: "Logs/DiagnosticReports", directoryHint: .isDirectory)

    for _ in 0..<20 {
      if let report = CrashReport.newest(in: reports, process: "TheseusRunner", since: date) {
        return Set(CrashReport.crashedImages(in: report).compactMap { images[$0.uuidString] })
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
    if artifacts[path] != nil {
      crashedArtifacts.insert(path)
      extensions[path]?.announce()
      revision += 1
      return
    }

    guard registry.extensions[path] != nil else { return }

    editRegistry { registry in
      registry.extensions[path]?.crashed = true
      registry.extensions[path]?.enabled = false
    }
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
