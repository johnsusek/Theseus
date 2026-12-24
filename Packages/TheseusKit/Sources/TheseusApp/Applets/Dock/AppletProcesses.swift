import AppKit
import Observation
import TheseusCore

/// Theseus's side of the applets in the Dock, which the agent runs whether or not Theseus does. It writes their bundles and opens them,
/// asks the agent about them over its control service, and hears from it what happens to them. At launch it writes again every bundle
/// that a newer Theseus would write differently.
@MainActor @Observable
public final class AppletProcesses {
  @ObservationIgnored private let runtime: AppletRuntime
  @ObservationIgnored private var agent: NSXPCConnection?
  @ObservationIgnored private var restartedAgent = false
  /// The applets whose processes are connected, by library id, as the agent last reported them.
  private var statuses: [String: ControlStatus] = [:]

  /// What happens to an applet's process, for its Claude panel and its conversations.
  enum Event {
    case connected, ended
    /// The applet became or stopped being the active app; `frame` is its key window's.
    case activation(active: Bool, frame: NSRect)
    case showPanel(frame: NSRect?)
    /// The person pressed the build banner's button, which showed these errors.
    case fixBuild(String)
    /// The person chose a trigger that waits for approval in File > Triggers, by its file's path.
    case approveTrigger(String)
    /// A file dropped on one of the applet's windows was copied in, at this path in the applet's folder.
    case imported(String)
  }

  @ObservationIgnored var onEvent: (_ folder: URL, _ event: Event) -> Void = { _, _ in }

  init(runtime: AppletRuntime) { self.runtime = runtime }

  /// The library's applets, sorted by name.
  static var applets: [URL] { LocalArtifacts.libraryFolders().filter(AppletBundle.isDocked) }

  private static func folder(of applet: String) -> URL { LocalArtifacts.library.appending(path: "\(applet)/applet", directoryHint: .isDirectory).standardizedFileURL }

  public func start() {
    connect()

    Task {
      for folder in Self.applets {
        do {
          guard let record = try AppletBundle.record(of: folder) else { continue }

          // A bundle the person deleted is made again only when they open the applet from File > Open Theseus Applet.
          let source = try source(for: folder, drawn: drawIcon(of: folder))

          if FileManager.default.fileExists(atPath: record.bundle), try AppletBundle.isStale(record, for: source) {
            _ = try await AppletBundle.write(source, at: record.bundleURL, folder: folder)
            log.notice("Applet bundle \(record.bundle, privacy: .public) written again")
          }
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

  /// Opens the applet's bundle, writing it first when it is missing. Its process then asks the agent for its listener.
  func open(_ folder: URL) async throws {
    var record = try AppletBundle.record(of: folder)

    if record.map({ !FileManager.default.fileExists(atPath: $0.bundle) }) ?? true {
      let source = try source(for: folder, drawn: drawIcon(of: folder))

      try FileManager.default.createDirectory(at: AppletBundle.folder, withIntermediateDirectories: true)
      record = try await AppletBundle.write(source, at: record?.bundleURL ?? AppletBundle.bundleURL(name: source.name, id: source.id), folder: folder)
    }

    guard let record else { return }

    let configuration = NSWorkspace.OpenConfiguration()

    configuration.activates = true
    try await NSWorkspace.shared.openApplication(at: record.bundleURL, configuration: configuration)
  }

  /// The applet's manifest `symbol` or `tint` changed: writes the new icon into the bundle, signs it again, which records the new code
  /// hash for the agent's next listener, and sets the running applet's Dock tile. Does nothing when the icon is the one the bundle has.
  /// Returns what is wrong with the symbol or tint, whose icon is then the template's.
  @discardableResult
  func updateIcon(of folder: URL) async throws -> [String] {
    let drawn = drawIcon(of: folder)

    guard let record = try AppletBundle.record(of: folder), FileManager.default.fileExists(atPath: record.bundle) else { return drawn.problems }

    let source = try source(for: folder, drawn: drawn)
    let icns = try Data(contentsOf: source.icon)

    guard try AppletBundle.isStale(record, for: source) else { return drawn.problems }

    _ = try await AppletBundle.write(source, at: record.bundleURL, folder: folder)

    if isConnected(folder) { try await call(.setIcon(applet: AppletBundle.id(of: folder), icns: icns)) }

    return drawn.problems
  }

  /// The Projects window Artifacts list's Move to Trash: quits the applet and moves its bundle and library entry to the Trash.
  func trash(_ folder: URL) async throws {
    let id = AppletBundle.id(of: folder)
    let record = try AppletBundle.record(of: folder)

    try await call(.remove(applet: id))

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

  /// Opens the applet and waits until its newest build loaded in its process, for `show_applet`. Nil for an applet with no Swift files,
  /// which builds nothing.
  func show(_ folder: URL) async throws -> ControlSettled? {
    try await open(folder)

    guard !AppletSources.files(in: folder).isEmpty else { return nil }

    return try await settle(folder, evenIfHeld: false)
  }

  // MARK: What the agent knows

  /// The folders of the applets whose processes are connected.
  var connectedFolders: [URL] { statuses.keys.map(Self.folder) }

  func isConnected(_ folder: URL) -> Bool { statuses[AppletBundle.id(of: folder)] != nil }

  /// How the applet's build stands, nil while its process is not connected.
  func build(of folder: URL) -> ControlStatus.Build? { statuses[AppletBundle.id(of: folder)]?.build }

  /// A turn runs in one of the applet's conversations, so its saved sources wait for `settle`; or the last one ended.
  func hold(_ folder: URL, _ held: Bool) { tell(.hold(applet: AppletBundle.id(of: folder), held: held)) }

  /// Waits up to 30 seconds for the applet's process, then until its newest sources are built and loaded there.
  func settle(_ folder: URL, evenIfHeld: Bool) async throws -> ControlSettled {
    try JSONDecoder().decode(ControlSettled.self, from: await call(.settle(applet: AppletBundle.id(of: folder), evenIfHeld: evenIfHeld)))
  }

  func act(_ action: RunnerAction, on scene: RunnerScene, of folder: URL) async throws -> RunnerAnswer {
    try JSONDecoder().decode(RunnerAnswer.self, from: await call(.act(applet: AppletBundle.id(of: folder), scene: scene.id, action: action)))
  }

  /// What the applet logged, then the compiler's output when its newest sources do not build.
  func console(of folder: URL) async throws -> [String] {
    try JSONDecoder().decode([String].self, from: await call(.console(applet: AppletBundle.id(of: folder))))
  }

  /// What the running applet's kit found in the collections its views have read.
  func loadReport(of folder: URL) async throws -> AppletLoadReport {
    try JSONDecoder().decode(AppletLoadReport.self, from: await call(.loadReport(applet: AppletBundle.id(of: folder))))
  }

  /// Replaces data files as one change, in turn with the applet's own writes, and shows the applet what changed.
  func saveBatch(_ changes: [String: Data?], replacing expected: [String: Data?], in folder: URL) async throws {
    let changes = changes.map { ControlDataChange(name: $0.key, data: $0.value, expected: expected[$0.key] ?? nil) }

    try await call(.saveBatch(applet: AppletBundle.id(of: folder), changes: changes))
  }

  /// Saves the applet's folder as a version when it changed since the last.
  func commit(_ folder: URL, _ message: String, prompt: String? = nil) { tell(.commit(applet: AppletBundle.id(of: folder), message: message, prompt: prompt)) }

  /// Edit Prompt: puts the folder back as it was before the turn of the first of `prompts`, message uuids in turn order, that saved a
  /// version.
  func restore(_ folder: URL, before prompts: [String]) async throws { try await call(.restore(applet: AppletBundle.id(of: folder), prompts: prompts)) }

  /// Copies the file at `url` into the applet, such as a file attached to the applet panel's prompt. Claude reads its preview and writes
  /// its path into records.
  func importAttachment(at url: URL, into folder: URL) async throws -> ControlAttachment {
    try JSONDecoder().decode(ControlAttachment.self, from: await call(.importAttachment(applet: AppletBundle.id(of: folder), path: url.path)))
  }

  func setTriggerRunning(_ running: Bool, in folder: URL) { tell(.setTriggerRunning(applet: AppletBundle.id(of: folder), running: running)) }

  /// Theseus saved the registry, so the agent reads every running applet's approval and grants again.
  func registryChanged() { tell(.registryChanged) }

  // MARK: The agent

  /// Connects to the agent's control service and says hello, which the agent answers with the applets that run and then with what
  /// waited for Theseus. launchd starts the agent when it is not running.
  private func connect() {
    let connection = NSXPCConnection(machServiceName: AppletRendezvousNames.control)

    connection.remoteObjectInterface = NSXPCInterface(with: AppletControlProtocol.self)
    connection.exportedInterface = NSXPCInterface(with: AppletControlEventsProtocol.self)
    connection.exportedObject = ControlEvents { [weak self] event in self?.handle(event) }
    // The agent restarted, as after an update, and knows no Theseus until the next hello.
    connection.interruptionHandler = { [weak self] in Task { @MainActor in self?.greet() } }
    connection.invalidationHandler = { [weak self] in Task { @MainActor in self?.agentLost() } }
    connection.resume()
    agent = connection
    greet()
  }

  private func greet() {
    Task {
      do {
        let hello = try JSONDecoder().decode(ControlHello.self, from: await call(.hello))
        let bundled = ControlHello.stamp(ofExecutable: Bundle.main.bundleURL.appending(path: "Contents/MacOS/TheseusAgent").path)

        // launchd keeps the agent it started before an update replaced Theseus.
        if hello.executable != bundled { restartAgent() }

        take(hello.applets)
      } catch {
        // An agent from before it ran the applets answers no hello.
        log.error("The agent did not answer hello: \(error.localizedDescription, privacy: .public)")
        take([])
        restartAgent()
      }
    }
  }

  /// Ends the agent, so launchd starts it again from this Theseus's bundle and the applets it ran connect to that one. Once a launch,
  /// since an agent that belongs to another copy of Theseus never comes to match.
  private func restartAgent() {
    guard !restartedAgent else { return }

    let process = Process()

    restartedAgent = true
    process.executableURL = URL(filePath: "/bin/launchctl")
    process.arguments = ["kickstart", "-k", "gui/\(getuid())/net.johnsolo.Theseus.agent"]

    do {
      try process.run()
      log.notice("Asked launchd to restart the agent, which is not the one in this Theseus's bundle")
    } catch {
      log.error("The agent was not restarted: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// The agent is not registered yet, as on a first launch, so the service has no name to connect to.
  private func agentLost() {
    agent = nil
    take([])

    Task {
      do {
        try await Task.sleep(for: .seconds(5))
      } catch {
        return
      }

      if agent == nil { connect() }
    }
  }

  /// Makes a call the agent answers with data, or throws why it failed.
  @discardableResult
  private func call(_ call: ControlCall) async throws -> Data {
    guard let agent else { throw ToolFailure("Theseus's agent is not running.") }

    let message = try call.message()

    return try await withCheckedThrowingContinuation { continuation in
      let proxy = agent.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? AppletControlProtocol
      guard let proxy else { return continuation.resume(throwing: ToolFailure("Theseus's agent is not running.")) }

      proxy.send(message) { data, failure in
        guard let data else { return continuation.resume(throwing: ToolFailure(failure ?? "The agent did not reply.")) }

        continuation.resume(returning: data)
      }
    }
  }

  /// Makes a call whose answer nothing waits for; a failure is logged.
  private func tell(_ call: ControlCall) {
    Task {
      do {
        try await self.call(call)
      } catch {
        log.error("The agent refused a call: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Every applet that runs, as the agent's hello lists them. Each counts as connected anew, since an agent that restarted knows
  /// nothing Theseus told the one before it, and one no longer listed ended.
  private func take(_ applets: [ControlStatus]) {
    let listed = Set(applets.map(\.applet))

    for applet in statuses.keys where !listed.contains(applet) { take(ControlStatus(applet: applet, isConnected: false, isActive: false, frame: .zero, build: .idle)) }

    statuses = [:]

    for status in applets { take(status) }
  }

  private func take(_ status: ControlStatus) {
    let folder = Self.folder(of: status.applet)
    let known = statuses[status.applet]

    statuses[status.applet] = status.isConnected ? status : nil

    if status.isConnected, known == nil { onEvent(folder, .connected) }

    if !status.isConnected, known != nil { return onEvent(folder, .ended) }

    if status.isConnected, known?.isActive != status.isActive || known?.frame != status.frame { onEvent(folder, .activation(active: status.isActive, frame: status.frame)) }
  }

  private func handle(_ event: ControlEvent) {
    switch event {
    case .status(let status): take(status)
    case .showPanel(let applet, let frame): onEvent(Self.folder(of: applet), .showPanel(frame: frame))
    case .fixBuild(let applet, let problem): onEvent(Self.folder(of: applet), .fixBuild(problem))
    case .approveTrigger(let applet, let path): onEvent(Self.folder(of: applet), .approveTrigger(path))
    case .imported(let applet, let paths):
      for path in paths { onEvent(Self.folder(of: applet), .imported(path)) }
    }
  }
}

/// The agent's events, which arrive off the main thread. One that does not decode is logged.
private final class ControlEvents: NSObject, AppletControlEventsProtocol, Sendable {
  private let take: @MainActor @Sendable (ControlEvent) -> Void

  init(take: @escaping @MainActor @Sendable (ControlEvent) -> Void) { self.take = take }

  func post(_ event: Data) {
    do {
      let decoded = try ControlEvent(message: event)

      Task { @MainActor in take(decoded) }
    } catch {
      log.error("The agent sent an event that does not decode: \(error.localizedDescription, privacy: .public)")
    }
  }
}
