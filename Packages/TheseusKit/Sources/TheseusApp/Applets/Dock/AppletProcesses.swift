import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore

/// Theseus's side of the applets in the Dock, which the agent runs with their Claude conversations whether or not Theseus does. It asks
/// the agent for an applet's bundle and opens it itself, so the applet comes to the front, and hears from the agent which applets run.
/// An agent that is not the one in this Theseus's bundle, as after an update, is restarted once no turn works in an applet, and one that
/// does not answer is registered again.
@MainActor @Observable
public final class AppletProcesses {
  @ObservationIgnored private var agent: NSXPCConnection?
  /// The agent that runs is not the one in this bundle; it restarts when no turn works, once a launch.
  @ObservationIgnored private var isStale = false
  @ObservationIgnored private var restartedAgent = false
  @ObservationIgnored private var registeredAgain = false
  @ObservationIgnored private weak var triggers: Triggers?
  @ObservationIgnored private var isWorking = false
  /// The applets whose processes are connected, by library id, as the agent last reported them.
  private var statuses: [String: ControlStatus] = [:]

  /// The library's applets, sorted by name.
  static var applets: [URL] { LocalArtifacts.libraryFolders().filter(AppletBundle.isDocked) }

  private static let bundledAgent = Bundle.main.bundleURL.appending(path: "Contents/Library/LoginItems/TheseusAgent.app/Contents/MacOS/TheseusAgent")

  /// `triggers` registers the agent, which this waits for before it talks to the agent.
  public func start(triggers: Triggers) {
    self.triggers = triggers
    connect()
  }

  // MARK: Commands

  /// File > New Theseus Applet: a library entry named `name`, which the person vouches for, and its bundle, opened.
  func make(named name: String) async throws { try await open(JSONDecoder().decode(String.self, from: call(.make(name: name)))) }

  /// Opens the applet's bundle, which the agent writes first when it is missing.
  func open(_ folder: URL) async throws { try await open(JSONDecoder().decode(String.self, from: call(.open(applet: AppletBundle.id(of: folder))))) }

  /// Add to Dock, once the applet is in the library: opens its bundle, and the agent forks the conversation whose transcript is
  /// `transcript` into the applet's panel.
  func dock(_ folder: URL, forking transcript: URL?, settings: SessionSettings) async throws {
    try await open(JSONDecoder().decode(String.self, from: call(.dock(applet: AppletBundle.id(of: folder), transcript: transcript?.path, settings: settings))))
  }

  /// The Projects window Artifacts list's Move to Trash: the applet quits, and its bundle, library entry and builds go to the Trash.
  func trash(_ folder: URL) async throws { try await call(.trash(applet: AppletBundle.id(of: folder))) }

  /// Opens the applet and waits until its newest build loaded in its process, for `show_applet`. Nil for an applet with no Swift files,
  /// which builds nothing.
  func show(_ folder: URL) async throws -> ControlSettled? {
    try await open(folder)

    guard !AppletSources.files(in: folder).isEmpty else { return nil }

    return try await settle(folder)
  }

  /// Opens the bundle at `path`, which the agent wrote.
  private func open(_ path: String) async throws {
    let configuration = NSWorkspace.OpenConfiguration()

    configuration.activates = true
    try await NSWorkspace.shared.openApplication(at: URL(filePath: path, directoryHint: .isDirectory), configuration: configuration)
  }

  // MARK: What the agent knows

  func isConnected(_ folder: URL) -> Bool { statuses[AppletBundle.id(of: folder)] != nil }

  /// Whether the applet's newest build runs, builds or failed, nil while its process is not connected.
  func build(of folder: URL) -> ControlStatus.Build? { statuses[AppletBundle.id(of: folder)]?.build }

  /// Waits up to 30 seconds for the applet's process, then until its newest sources are built and loaded.
  func settle(_ folder: URL) async throws -> ControlSettled {
    try JSONDecoder().decode(ControlSettled.self, from: await call(.settle(applet: AppletBundle.id(of: folder))))
  }

  /// Replaces data files as one change, in turn with the applet's own writes, and shows the applet what changed.
  func saveBatch(_ changes: [String: Data?], replacing expected: [String: Data?], in folder: URL) async throws {
    let changes = changes.map { ControlDataChange(name: $0.key, data: $0.value, expected: expected[$0.key] ?? nil) }

    try await call(.saveBatch(applet: AppletBundle.id(of: folder), changes: changes))
  }

  /// Theseus saved the registry, so the agent reads every running applet's approval and grants again.
  func registryChanged() {
    Task {
      do {
        try await call(.registryChanged)
      } catch {
        log.error("The agent did not take the registry change: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  // MARK: The agent

  /// Connects to the agent's control service and says hello, which the agent answers with the applets that run. launchd starts the agent
  /// when it is not running.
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
      await triggers?.agentRegistered()
      // Registering ended the connection, and the one that follows it says hello.
      guard agent != nil else { return }

      do {
        let hello = try JSONDecoder().decode(ControlHello.self, from: await call(.hello))

        // launchd keeps the agent it started before an update replaced Theseus.
        isStale = hello.executable != ControlHello.stamp(ofExecutable: Self.bundledAgent.path)
        isWorking = hello.isWorking
        statuses = Dictionary(hello.applets.map { ($0.applet, $0) }) { $1 }
        restartIfIdle()
      } catch {
        log.error("The agent did not answer hello: \(error.localizedDescription, privacy: .public)")
        statuses = [:]
        registerAgain()
      }
    }
  }

  /// An agent that answers no hello is one launchd holds but cannot start, or one from before it was a helper app. Restarting it does
  /// nothing for the first, so it is registered from nothing. Once a launch, since macOS may be holding the agent for approval.
  private func registerAgain() {
    guard !registeredAgain, let triggers else { return }

    registeredAgain = true

    Task {
      await triggers.registerAgentAgain()
      log.notice("Registered the agent again, which did not answer")

      if agent != nil { greet() }
    }
  }

  /// Ends a stale agent, so launchd starts it again from this Theseus's bundle and the applets it ran connect to that one. Restarting
  /// ends the turns that run in applets' conversations, so it waits for the last to end. Once a launch, since an agent that belongs to
  /// another copy of Theseus never comes to match.
  private func restartIfIdle() {
    guard isStale, !isWorking, !restartedAgent else { return }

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
    statuses = [:]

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

  private func handle(_ event: ControlEvent) {
    switch event {
    case .status(let status):
      statuses[status.applet] = status.isConnected ? status : nil
    case .working(let working):
      isWorking = working
      restartIfIdle()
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
