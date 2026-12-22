import AppKit
import TheseusCore

/// Theseus's side of applets that run in their own processes. It keeps one listener per applet, hands each listener's endpoint to the agent,
/// where the applet's shell asks for it, and gives the runtime a `ProcessRunner` for each process that says hello. At launch it writes again
/// every bundle that a newer Theseus would write differently.
@MainActor
public final class AppletProcesses {
  private let runtime: AppletRuntime
  /// By library id.
  private var listeners: [String: AppletListener] = [:]
  /// Listeners a re-signed bundle replaced, by library id. They stay open because invalidating a listener cancels the connections it
  /// took, and a running applet keeps the code hash it launched with, so it could not connect to the new one.
  private var replaced: [String: [AppletListener]] = [:]
  /// Each connected process, by its number.
  private var runners: [Int: ProcessRunner] = [:]
  private var agent: NSXPCConnection?
  private var quitting = false

  /// What happens to an applet's process, for its Claude panel.
  enum Event {
    case connected, ended
    case shell(AppletListener.ShellEvent)
    /// A file dropped on one of the applet's windows was copied in, at this path in the applet's folder.
    case imported(String)
  }

  var onEvent: (_ folder: URL, _ event: Event) -> Void = { _, _ in }

  init(runtime: AppletRuntime) { self.runtime = runtime }

  /// The library's applets, sorted by name.
  static var applets: [URL] { LocalArtifacts.libraryFolders().filter(AppletBundle.isDocked) }

  public func start() {
    Task {
      for folder in Self.applets {
        do {
          guard var record = try AppletBundle.record(of: folder) else { continue }

          // A bundle the person deleted is made again only when they open the applet from File > Open Theseus Applet.
          let source = try source(for: folder, drawn: drawIcon(of: folder))

          if FileManager.default.fileExists(atPath: record.bundle), try AppletBundle.isStale(record, for: source) {
            record = try await AppletBundle.write(source, at: record.bundleURL, folder: folder)
            log.notice("Applet bundle \(record.bundle, privacy: .public) written again")
          }

          listen(folder, record)
        } catch {
          log.error("Applet \(folder.path, privacy: .public) not prepared: \(error.localizedDescription, privacy: .public)")
        }
      }
    }
  }

  /// The icon the applet's manifest asks for. A symbol or tint that does not exist is logged and gives the template look.
  private func drawIcon(of folder: URL) -> AppletIcon.Drawn {
    var manifest = LocalArtifact.Manifest(name: "")

    do {
      manifest = try ManifestCheck(folder: folder).manifest
    } catch {
      log.error("Applet manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
    }

    let drawn = AppletIcon.draw(for: manifest)

    for problem in drawn.problems { log.error("Applet \(AppletBundle.id(of: folder), privacy: .public) icon: \(problem, privacy: .public)") }

    return drawn
  }

  /// What the applet's bundle is written from now.
  private func source(for folder: URL, drawn: AppletIcon.Drawn) throws -> AppletBundle.Source {
    let resources = Bundle.main.resourceURL
    guard let stub = resources?.appending(path: "AppletStub"), FileManager.default.fileExists(atPath: stub.path) else { throw ToolFailure("Theseus has no AppletStub in its Resources.") }
    guard let template = Bundle.module.url(forResource: "AppletTemplate", withExtension: "icns") else { throw ToolFailure("Theseus has no AppletTemplate.icns in its Resources.") }

    var icon = template

    if let icns = drawn.icns {
      icon = FileManager.default.temporaryDirectory.appending(path: "\(AppletBundle.id(of: folder))-AppIcon.icns")
      try icns.write(to: icon)
    }

    let theseus = Bundle.main.bundleURL

    return AppletBundle.Source(
      id: AppletBundle.id(of: folder), name: runtime.name(of: folder), theseus: theseus, stub: stub, icon: icon,
      minimumSystemVersion: Bundle.main.infoDictionary?["LSMinimumSystemVersion"] as? String ?? "26.0",
      missingMessage: String(localized: .appletBundleTheseusMissing(path: theseus.path))
    )
  }

  // MARK: Commands

  /// File > New Theseus Applet: a library entry named `name`, its bundle, and the bundle opened.
  func make(named name: String) async throws {
    let folder = try AppletBundle.createEntry(named: name)

    // The user made the applet, so Claude may read and drive it while its sources change only through Claude's own saves.
    try runtime.trust.vouchForApplet(folder)
    try await open(folder)
  }

  /// Add to Dock: moves the applet's folder into the library, releases what pointed at the old path (its registration, its registry
  /// entry, its builds and runner) and opens the new applet, which keeps the user's vouch for the applet. Returns the applet's folder.
  func addToDock(_ folder: URL) async throws -> URL {
    let folder = LocalArtifact.canonicalFolder(folder)
    let sources = runtime.trust.vouchedSources(of: folder)
    let kept = try AddToDock.move(folder)

    runtime.forgetApplet(folder)
    if let sources { try runtime.trust.vouchForApplet(kept, sources: sources) }

    try await open(kept)
    return kept
  }

  /// Opens the applet's bundle, writing it first when it is missing.
  func open(_ folder: URL) async throws {
    var record = try AppletBundle.record(of: folder)

    if record.map({ !FileManager.default.fileExists(atPath: $0.bundle) }) ?? true {
      let source = try source(for: folder, drawn: drawIcon(of: folder))

      try FileManager.default.createDirectory(at: AppletBundle.folder, withIntermediateDirectories: true)
      record = try await AppletBundle.write(source, at: record?.bundleURL ?? AppletBundle.bundleURL(name: source.name, id: source.id), folder: folder)
    }

    guard let record else { return }

    if listeners[AppletBundle.id(of: folder)]?.codeHash != record.codeHash { listen(folder, record) }

    let configuration = NSWorkspace.OpenConfiguration()

    configuration.activates = true
    try await NSWorkspace.shared.openApplication(at: record.bundleURL, configuration: configuration)
  }

  /// The applet's manifest `symbol` or `tint` changed: writes the new icon into the bundle, signs it again, records the new code hash, makes
  /// the applet's listener again under it and hands the endpoint to the agent, and sets the running applet's Dock tile. Does nothing when the
  /// icon is the one the bundle has. Returns what is wrong with the symbol or tint, whose icon is then the template's.
  @discardableResult
  func updateIcon(of folder: URL) async throws -> [String] {
    let drawn = drawIcon(of: folder)

    guard let record = try AppletBundle.record(of: folder), FileManager.default.fileExists(atPath: record.bundle) else { return drawn.problems }

    let source = try source(for: folder, drawn: drawn)
    let icns = try Data(contentsOf: source.icon)

    guard try AppletBundle.isStale(record, for: source) else { return drawn.problems }

    listen(folder, try await AppletBundle.write(source, at: record.bundleURL, folder: folder))

    for runner in runners.values where runner.folder == LocalArtifact.canonicalFolder(folder) { runner.setIcon(icns) }

    return drawn.problems
  }

  /// The Projects window Artifacts list's Move to Trash: quits the applet and moves its bundle and library entry to the Trash.
  func trash(_ folder: URL) async throws {
    let id = AppletBundle.id(of: folder)
    let record = try AppletBundle.record(of: folder)

    for runner in runners.values where runner.folder == LocalArtifact.canonicalFolder(folder) {
      await runner.quit()
      ended(runner.slot)
    }

    listeners.removeValue(forKey: id)?.listener.invalidate()
    for old in replaced.removeValue(forKey: id) ?? [] { old.listener.invalidate() }
    rendezvous()?.unregister(applet: id)

    if let record, FileManager.default.fileExists(atPath: record.bundle) { try FileManager.default.trashItem(at: record.bundleURL, resultingItemURL: nil) }

    try FileManager.default.trashItem(at: AppletBundle.entry(of: folder), resultingItemURL: nil)
    runtime.forgetApplet(folder)

    do {
      try FileManager.default.removeItem(at: AppletBundle.buildFolder(for: id))
    } catch CocoaError.fileNoSuchFile {
    } catch {
      log.error("Applet build folder not removed: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Opens the applet and waits until its newest build loaded in its process, for `show_applet`. Returns the compiler's errors when the
  /// newest build failed and an older one runs, and nil for an applet with no Swift files, which builds nothing.
  func show(_ folder: URL) async throws -> (loaded: LoadedApplet, errors: [CompilerDiagnostic])? {
    try await open(folder)

    guard !AppletSources.files(in: folder).isEmpty else { return nil }

    for _ in 0..<300 where !runtime.isAppletConnected(folder) {
      try await Task.sleep(for: .milliseconds(100))
    }

    guard runtime.isAppletConnected(folder), let loaded = runtime.loadedApplet(at: ArtifactRegistry.key(for: folder)) else { throw ToolFailure("The applet did not connect to Theseus.") }

    let errors = try await loaded.settle {}
    return (loaded, errors)
  }

  /// The folders of the applets whose processes are connected.
  var connectedFolders: [URL] { Array(Set(runners.values.map(\.folder))) }

  /// Theseus is quitting: every applet quits first.
  func quitAll() async {
    quitting = true

    for runner in runners.values { await runner.quit() }
  }

  // MARK: Connections

  private func listen(_ folder: URL, _ record: AppletBundle.Record) {
    let id = AppletBundle.id(of: folder)
    let events = AppletListener.Events(
      calls: runtime.hostCalls,
      accepted: { [weak self] slot, connection in self?.accepted(slot, connection, folder: folder) },
      greeted: { [weak self] slot in self?.greeted(slot) },
      ended: { [weak self] slot in self?.ended(slot) },
      isCurrent: { [weak self] slot in self?.runners[slot]?.isConnected == true },
      shell: { [weak self] slot, event in
        guard let self, let runner = runners[slot] else { return }

        onEvent(runner.folder, .shell(event))
      },
      imported: { [weak self] slot, name, handle in
        guard let self, let runner = runners[slot] else { throw ToolFailure("The applet is not connected.") }

        let imported = try await runtime.importAttachment(named: name, from: handle, into: runner.folder)

        onEvent(runner.folder, .imported(imported.path))
        return imported.encoded
      }
    )

    if let old = listeners.removeValue(forKey: id) { replaced[id, default: []].append(old) }

    let listener = AppletListener(codeHash: record.codeHash, events: events)

    listeners[id] = listener
    rendezvous()?.register(applet: id, endpoint: listener.listener.endpoint)
  }

  private func accepted(_ slot: Int, _ connection: NSXPCConnection, folder: URL) {
    guard !quitting else { return connection.invalidate() }

    runners[slot] = ProcessRunner(slot: slot, folder: LocalArtifact.canonicalFolder(folder), connection: connection)
  }

  private func greeted(_ slot: Int) {
    guard let runner = runners[slot] else { return }

    runtime.appletConnected(runner)
    onEvent(runner.folder, .connected)
  }

  private func ended(_ slot: Int) {
    guard let runner = runners.removeValue(forKey: slot) else { return }

    runner.stop()
    runtime.appletDisconnected(runner)
    onEvent(runner.folder, .ended)
  }

  private func rendezvous() -> AppletRendezvousHostProtocol? {
    if agent == nil {
      let connection = NSXPCConnection(machServiceName: AppletRendezvousNames.hosts)

      connection.remoteObjectInterface = NSXPCInterface(with: AppletRendezvousHostProtocol.self)
      // The agent restarted or is not running yet; either way it holds none of the endpoints.
      connection.interruptionHandler = { [weak self] in Task { @MainActor in self?.agentLost(invalidated: false) } }
      connection.invalidationHandler = { [weak self] in Task { @MainActor in self?.agentLost(invalidated: true) } }
      connection.resume()
      agent = connection
    }

    return agent?.remoteObjectProxyWithErrorHandler { error in
      log.error("Agent's applet rendezvous failed: \(error.localizedDescription, privacy: .public)")
    } as? AppletRendezvousHostProtocol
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

      for (id, listener) in listeners { rendezvous()?.register(applet: id, endpoint: listener.listener.endpoint) }
    }
  }
}
