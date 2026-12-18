import AppKit
import MachO
@_spi(Host) import TheseusExtensionKit
import TheseusCore

/// Builds the approved extension folders, loads each build into Theseus and makes every project window its own `Main()` of the newest
/// one. It is the only caller of `dlopen`. A loaded build is never unloaded, so each reload leaves the one before mapped until Theseus
/// quits. It also keeps the crash guard: the load marker, the images of this launch and the check of the last launch's crash report.
@MainActor @Observable
final class ExtensionLoader {
  @ObservationIgnored private let builds: ExtensionBuilds
  @ObservationIgnored private let store = ExtensionStore(folder: appFolder)
  @ObservationIgnored private var registry = ExtensionRegistry()
  /// Every extension met in this launch, by folder path; only approved ones build.
  @ObservationIgnored private var extensions: [String: LoadedExtension] = [:]
  /// Each window's instances, by folder path.
  @ObservationIgnored private var instances: [ObjectIdentifier: [String: ExtensionInstance]] = [:]
  /// The open project windows, each loading the extensions in its scope.
  @ObservationIgnored private var windows: [ProjectWindowController] = []
  /// The builds loaded in this launch, for the next launch to match a crash report against.
  @ObservationIgnored private var images = ExtensionImages(launchedAt: .now)
  /// The folders being loaded now, as the load marker lists them.
  @ObservationIgnored private var loading: [String] = []
  /// Folders found to have crashed Theseus whose notice no window has shown yet.
  @ObservationIgnored private var unnoticed: [String] = []
  /// Changes with any extension's approval, build or windows, so the lists that show extensions follow.
  private(set) var revision = 0

  init() {
    let bundle = Bundle.main.bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
    let sdk = ExtensionSDK(modules: bundle.appending(path: "Resources/ExtensionSDK", directoryHint: .isDirectory), frameworks: bundle.appending(path: "Frameworks", directoryHint: .isDirectory))

    builds = ExtensionBuilds(sdk: sdk, directory: URL.cachesDirectory.appending(path: "net.johnsolo.Theseus/Extensions", directoryHint: .isDirectory))

    do {
      registry = try store.readRegistry()
    } catch {
      log.error("Extension registry not read: \(error.localizedDescription, privacy: .public)")
    }

    checkLastLaunch()
  }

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

  func approval(of folder: URL) -> ExtensionApproval { registry.approval(of: folder) }

  /// The name `Main` gave when the extension last loaded, or its folder's before it ever has.
  func name(of folder: URL) -> String { registry.extensions[folder.standardizedFileURL.path]?.name ?? folder.lastPathComponent }

  // MARK: Loading

  /// The extension in `folder`. One that is on builds on first use and is watched for edits from then on; any other is never built.
  func load(_ folder: URL) -> LoadedExtension {
    let folder = folder.standardizedFileURL
    let loaded = extensions[folder.path] ?? LoadedExtension(build: builds.build(for: folder))

    extensions[folder.path] = loaded
    guard approval(of: folder) == .on else { return loaded }

    loaded.build.observe(self) { [weak self, weak loaded] in
      guard let self, let loaded else { return }

      buildChanged(loaded)
    }
    Task { await loaded.build.current() }
    return loaded
  }

  /// Loads a new build as soon as it is made; one that fails to load leaves the one before running. The load marker names the folder
  /// from before `dlopen` until two seconds after every window made its instance, so a crash in between turns it off at next launch.
  private func buildChanged(_ loaded: LoadedExtension) {
    guard approval(of: loaded.folder) == .on else { return }

    if case .built(let dylib, let generation) = loaded.build.result, generation > loaded.generation, loaded.failure?.generation != generation {
      let path = loaded.folder.path

      mark(path, loading: true)

      do {
        let opened = try open(dylib)

        loaded.loaded(opened.type, generation: generation)
        record(opened.image, for: path)
      } catch {
        loaded.failedToLoad(generation: generation, reason: String(describing: error))
      }

      loaded.announce()
      activate(loaded, in: windows)

      Task { [weak self] in
        do {
          try await Task.sleep(for: .seconds(2))
        } catch {
          return
        }

        self?.mark(path, loading: false)
      }
    } else {
      loaded.announce()
    }

    revision += 1
  }

  private struct LoadFailure: Error, CustomStringConvertible {
    let description: String
  }

  /// Each build loads from a path of its own, since `dlopen` returns the image it already holds for a path it knows.
  private func open(_ dylib: URL) throws -> (type: any TheseusExtension.Type, image: UUID?) {
    guard let handle = dlopen(dylib.path, RTLD_NOW | RTLD_LOCAL) else { throw LoadFailure(description: String(cString: dlerror())) }
    guard let symbol = dlsym(handle, ExtensionSources.entrySymbol) else { throw LoadFailure(description: "\(dylib.path) has no \(ExtensionSources.entrySymbol).") }

    let make = unsafeBitCast(symbol, to: (@convention(c) () -> UnsafeMutableRawPointer).self)

    return (Unmanaged<ExtensionBox>.fromOpaque(make()).takeRetainedValue().type, Self.imageUUID(of: symbol))
  }

  /// The Mach-O UUID of the image holding `symbol`, which crash reports name images by.
  private static func imageUUID(of symbol: UnsafeMutableRawPointer) -> UUID? {
    var info = Dl_info()
    guard dladdr(symbol, &info) != 0, let base = info.dli_fbase else { return nil }

    let header = base.load(as: mach_header_64.self)
    var command = UnsafeRawPointer(base).advanced(by: MemoryLayout<mach_header_64>.size)

    for _ in 0..<header.ncmds {
      let load = command.load(as: load_command.self)

      if load.cmd == LC_UUID { return UUID(uuid: command.load(as: uuid_command.self).uuid) }

      command = command.advanced(by: Int(load.cmdsize))
    }

    return nil
  }

  /// Makes the instance of the newest build in each window whose scope holds the extension, and keeps the name it gives.
  private func activate(_ loaded: LoadedExtension, in windows: [ProjectWindowController]) {
    for window in windows where Self.isExtensionFolder(loaded.folder, project: window.project) {
      guard let instance = instance(of: loaded, in: window) else { continue }

      // Its body runs here too, so a trap in it falls inside the load marker's time.
      _ = instance.main.viewerTabs

      let name = instance.main.name

      if registry.extensions[loaded.folder.path]?.name != name { editRegistry { $0.extensions[loaded.folder.path]?.name = name } }
    }
  }

  /// The window's instance of the newest build loaded, made when the window has none or an older one. Its context lasts across reloads.
  /// An extension that is not on has none.
  func instance(of loaded: LoadedExtension, in window: ProjectWindowController) -> ExtensionInstance? {
    guard approval(of: loaded.folder) == .on, let type = loaded.type else { return nil }

    let key = ObjectIdentifier(window)
    let existing = instances[key]?[loaded.folder.path]

    if let existing, existing.generation == loaded.generation { return existing }

    let context = existing?.context ?? TheseusContext(host: WindowExtensionHost(loaded: loaded))
    let instance = ExtensionInstance(main: type.init(), context: context, generation: loaded.generation)

    instances[key, default: [:]][loaded.folder.path] = instance
    return instance
  }

  // MARK: Windows

  /// The first time a project window comes to the front it loads the extensions in its scope that are on; every time, it shows any
  /// crash notice waiting for one of them. Restored windows and new ones both pass here, and a window hidden at launch loads nothing.
  func windowBecameMain(_ window: ProjectWindowController) {
    if !windows.contains(where: { $0 === window }) {
      windows.append(window)

      for folder in Self.scope(window.project) where approval(of: folder) == .on {
        activate(load(folder), in: [window])
      }

      revision += 1
    }

    showNotice(in: window)
  }

  /// A closing window lets go of its instances.
  func closeWindow(_ window: ProjectWindowController) {
    windows.removeAll { $0 === window }
    instances[ObjectIdentifier(window)] = nil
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

    return loaded.type == nil ? .building : .running
  }

  /// The Viewer tabs of the running extensions in the window's scope.
  func viewerTabs(in window: ProjectWindowController) -> [ExtensionTabEntry] {
    _ = revision
    guard windows.contains(where: { $0 === window }) else { return [] }

    return Self.scope(window.project).flatMap { folder -> [ExtensionTabEntry] in
      guard let loaded = extensions[folder.path], let instance = instance(of: loaded, in: window) else { return [] }

      return instance.main.viewerTabs.map { ExtensionTabEntry(title: $0.title, extensionName: instance.main.name, address: ExtensionAddress(id: loaded.id, tab: $0.id)) }
    }
  }

  // MARK: Approval

  /// Asks in a sheet on `window` to load the extension in `folder`. Approving it builds and loads it in every window whose scope holds
  /// it. It has never been built, so the sheet names its folder.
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

  /// Turns an approved extension on or off. Turning on also clears a crash. An extension turned off keeps its image mapped, but no
  /// window keeps an instance and its tabs say it is off.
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
    let loaded = load(folder)

    activate(loaded, in: windows)
    loaded.announce()
    revision += 1
  }

  private func stop(_ path: String) {
    for key in instances.keys { instances[key]?[path] = nil }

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

  // MARK: Crash guard

  /// A folder left in the load marker crashed Theseus while loading. A crash report written since the last launch names any other
  /// extension that crashed it; the report can land after this launch starts, so the folder is checked again every two seconds for 30.
  private func checkLastLaunch() {
    let previous: ExtensionImages?

    do {
      for path in try store.readMarker() { markCrashed(path) }

      try store.writeMarker([])
      previous = try store.readImages()
      try store.writeImages(images)
    } catch {
      return log.error("Extension crash guard not read: \(error.localizedDescription, privacy: .public)")
    }

    guard let previous, !previous.folders.isEmpty, !readCrashReport(since: previous) else { return }

    Task { [weak self] in
      for _ in 0..<15 {
        do {
          try await Task.sleep(for: .seconds(2))
        } catch {
          return
        }

        guard let self, !readCrashReport(since: previous) else { return }
      }
    }
  }

  /// Marks the extensions with code on the crashed thread of the newest report since the last launch; false when there is no report yet.
  private func readCrashReport(since previous: ExtensionImages) -> Bool {
    let reports = URL.libraryDirectory.appending(path: "Logs/DiagnosticReports", directoryHint: .isDirectory)
    guard let report = CrashReport.newest(in: reports, process: ProcessInfo.processInfo.processName, since: previous.launchedAt) else { return false }

    for image in CrashReport.crashedImages(in: report) {
      if let path = previous.folders[image.uuidString] { markCrashed(path) }
    }

    return true
  }

  private func markCrashed(_ path: String) {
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

  private func mark(_ path: String, loading isLoading: Bool) {
    if isLoading {
      loading.append(path)
    } else if let index = loading.firstIndex(of: path) {
      loading.remove(at: index)
    }

    do {
      try store.writeMarker(loading)
    } catch {
      log.error("Extension load marker not written: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func record(_ image: UUID?, for path: String) {
    guard let image else { return log.error("No image UUID for the extension in \(path, privacy: .public)") }

    images.folders[image.uuidString] = path

    do {
      try store.writeImages(images)
    } catch {
      log.error("Extension images not written: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// A quit ends the launch cleanly, so the next one looks for no crash report and finds no marker.
  func quit() {
    loading = []
    images.folders = [:]

    do {
      try store.writeMarker([])
      try store.writeImages(images)
    } catch {
      log.error("Extension crash guard not reset at quit: \(error.localizedDescription, privacy: .public)")
    }
  }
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

/// One window's `Main()` of one build, with the context it was given.
@MainActor
final class ExtensionInstance {
  let main: any TheseusExtension
  let context: TheseusContext
  let generation: Int

  init(main: any TheseusExtension, context: TheseusContext, generation: Int) {
    self.main = main
    self.context = context
    self.generation = generation
  }
}

/// What a window does for an extension's context.
@MainActor
final class WindowExtensionHost: ExtensionHost {
  private weak var loaded: LoadedExtension?

  init(loaded: LoadedExtension) { self.loaded = loaded }

  func log(_ line: String) { loaded?.print(line) }
}
