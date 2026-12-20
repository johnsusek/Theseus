import AppKit
import TheseusCore

/// Theseus's side of apps that run in their own processes. It keeps one listener per app, hands each listener's endpoint to the agent,
/// where the app's shell asks for it, and gives the loader a `ProcessRunner` for each process that says hello. At launch it writes again
/// every bundle that a newer Theseus would write differently.
@MainActor
final class AppHost {
  private let loader: ExtensionLoader
  /// By library id.
  private var listeners: [String: AppListener] = [:]
  /// Each connected process, by its number.
  private var runners: [Int: ProcessRunner] = [:]
  private var agent: NSXPCConnection?
  private var quitting = false

  init(loader: ExtensionLoader) { self.loader = loader }

  /// The library's apps, sorted by name.
  static var apps: [URL] { LocalArtifacts.libraryFolders().filter(AppBundle.isApp) }

  func start() {
    Task {
      for folder in Self.apps {
        do {
          guard var record = try AppBundle.record(of: folder) else { continue }

          // A bundle the person deleted is made again only when they open the app from File > Open App.
          if FileManager.default.fileExists(atPath: record.bundle), try AppBundle.isStale(record, for: source(for: folder)) {
            record = try await AppBundle.write(source(for: folder), at: record.bundleURL, folder: folder)
            log.notice("App bundle \(record.bundle, privacy: .public) written again")
          }

          listen(folder, record)
        } catch {
          log.error("App \(folder.path, privacy: .public) not prepared: \(error.localizedDescription, privacy: .public)")
        }
      }
    }
  }

  /// What the app's bundle is written from now.
  private func source(for folder: URL) throws -> AppBundle.Source {
    let resources = Bundle.main.resourceURL
    guard let stub = resources?.appending(path: "AppStub"), FileManager.default.fileExists(atPath: stub.path) else { throw ToolFailure("Theseus has no AppStub in its Resources.") }
    guard let icon = Bundle.main.url(forResource: "AppTemplate", withExtension: "icns") else { throw ToolFailure("Theseus has no AppTemplate.icns in its Resources.") }

    let theseus = Bundle.main.bundleURL

    return AppBundle.Source(
      id: AppBundle.id(of: folder), name: loader.name(of: folder), theseus: theseus, stub: stub, icon: icon,
      minimumSystemVersion: Bundle.main.infoDictionary?["LSMinimumSystemVersion"] as? String ?? "26.0",
      missingMessage: String(localized: .appBundleTheseusMissing(path: theseus.path))
    )
  }

  // MARK: Commands

  /// File > New Theseus App: a library entry named `name`, its bundle, and the bundle opened.
  func make(named name: String) async throws {
    try await open(AppBundle.createEntry(named: name))
  }

  /// Opens the app's bundle, writing it first when it is missing.
  func open(_ folder: URL) async throws {
    var record = try AppBundle.record(of: folder)

    if record.map({ !FileManager.default.fileExists(atPath: $0.bundle) }) ?? true {
      let source = try source(for: folder)

      try FileManager.default.createDirectory(at: AppBundle.folder, withIntermediateDirectories: true)
      record = try await AppBundle.write(source, at: record?.bundleURL ?? AppBundle.bundleURL(name: source.name, id: source.id), folder: folder)
    }

    guard let record else { return }

    if listeners[AppBundle.id(of: folder)]?.codeHash != record.codeHash { listen(folder, record) }

    let configuration = NSWorkspace.OpenConfiguration()

    configuration.activates = true
    try await NSWorkspace.shared.openApplication(at: record.bundleURL, configuration: configuration)
  }

  /// Settings > Artifacts' Move to Trash: quits the app and moves its bundle and library entry to the Trash.
  func trash(_ folder: URL) async throws {
    let id = AppBundle.id(of: folder)
    let record = try AppBundle.record(of: folder)

    for runner in runners.values where runner.folder == folder {
      await runner.quit()
      ended(runner.slot)
    }

    listeners.removeValue(forKey: id)?.listener.invalidate()
    rendezvous()?.unregister(app: id)

    if let record, FileManager.default.fileExists(atPath: record.bundle) { try FileManager.default.trashItem(at: record.bundleURL, resultingItemURL: nil) }

    try FileManager.default.trashItem(at: AppBundle.entry(of: folder), resultingItemURL: nil)
    loader.forgetApp(folder)

    do {
      try FileManager.default.removeItem(at: AppBundle.buildFolder(for: id))
    } catch CocoaError.fileNoSuchFile {
    } catch {
      log.error("App build folder not removed: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Opens the app and waits until its newest build loaded in its process, for `show_artifact`. Returns the compiler's errors when the
  /// newest build failed and an older one runs, and nil for an app with no Swift files, which builds nothing.
  func show(_ folder: URL) async throws -> (loaded: LoadedExtension, errors: [CompilerDiagnostic])? {
    try await open(folder)

    guard !ExtensionSources.files(in: folder).isEmpty else { return nil }

    for _ in 0..<300 where !loader.isAppConnected(folder) {
      try await Task.sleep(for: .milliseconds(100))
    }

    guard loader.isAppConnected(folder), let loaded = loader.loadedExtension(at: folder.standardizedFileURL.path) else { throw ToolFailure("The app did not connect to Theseus.") }

    let errors = try await loaded.settle {}
    return (loaded, errors)
  }

  /// Theseus is quitting: every app quits first.
  func quitAll() async {
    quitting = true

    for runner in runners.values { await runner.quit() }
  }

  // MARK: Connections

  private func listen(_ folder: URL, _ record: AppBundle.Record) {
    let id = AppBundle.id(of: folder)
    let events = AppListener.Events(
      calls: loader.hostCalls,
      accepted: { [weak self] slot, connection in self?.accepted(slot, connection, folder: folder) },
      greeted: { [weak self] slot in self?.greeted(slot) },
      ended: { [weak self] slot in self?.ended(slot) },
      isCurrent: { [weak self] slot in self?.runners[slot]?.isConnected == true },
      imported: { [weak self] slot, name, handle in
        guard let self, let runner = runners[slot] else { throw ToolFailure("The app is not connected.") }

        return try await loader.importAttachment(named: name, from: handle, into: runner.folder)
      }
    )

    listeners.removeValue(forKey: id)?.listener.invalidate()

    let listener = AppListener(codeHash: record.codeHash, events: events)

    listeners[id] = listener
    rendezvous()?.register(app: id, endpoint: listener.listener.endpoint)
  }

  private func accepted(_ slot: Int, _ connection: NSXPCConnection, folder: URL) {
    guard !quitting else { return connection.invalidate() }

    runners[slot] = ProcessRunner(slot: slot, folder: folder.standardizedFileURL, connection: connection)
  }

  private func greeted(_ slot: Int) {
    guard let runner = runners[slot] else { return }

    loader.appConnected(runner)
  }

  private func ended(_ slot: Int) {
    guard let runner = runners.removeValue(forKey: slot) else { return }

    runner.stop()
    loader.appDisconnected(runner)
  }

  private func rendezvous() -> AppRendezvousHostProtocol? {
    if agent == nil {
      let connection = NSXPCConnection(machServiceName: AppRendezvousNames.hosts)

      connection.remoteObjectInterface = NSXPCInterface(with: AppRendezvousHostProtocol.self)
      // The agent restarted or is not running yet; either way it holds none of the endpoints.
      connection.interruptionHandler = { [weak self] in Task { @MainActor in self?.agentLost(invalidated: false) } }
      connection.invalidationHandler = { [weak self] in Task { @MainActor in self?.agentLost(invalidated: true) } }
      connection.resume()
      agent = connection
    }

    return agent?.remoteObjectProxyWithErrorHandler { error in
      log.error("Agent's app rendezvous failed: \(error.localizedDescription, privacy: .public)")
    } as? AppRendezvousHostProtocol
  }

  private func agentLost(invalidated: Bool) {
    if invalidated { agent = nil }

    guard !quitting, !listeners.isEmpty else { return }

    Task {
      do {
        try await Task.sleep(for: .seconds(invalidated ? 5 : 1))
      } catch {
        return
      }

      for (id, listener) in listeners { rendezvous()?.register(app: id, endpoint: listener.listener.endpoint) }
    }
  }
}
