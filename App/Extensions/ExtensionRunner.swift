import ExtensionFoundation
import ExtensionKit
import Foundation
import TheseusCore

/// Theseus's connection to the runner, the sandboxed process every extension's code runs in. It starts the process on first use,
/// loads builds into it and says when it exits; ExtensionKit reports any exit, a crash or not, the same way.
@MainActor
final class ExtensionRunner {
  static let bundleIdentifier = "net.johnsolo.Theseus.runner"

  /// The runner in this app's bundle. ExtensionKit finds it once LaunchServices has registered the app.
  private(set) var identity: AppExtensionIdentity?
  /// When the running process started, which its crash report comes after.
  private(set) var startedAt = Date.distantPast
  private(set) var startedUptime = ContinuousClock.now
  private var process: AppExtensionProcess?
  private var connection: NSXPCConnection?
  private var starting: Task<Void, Error>?
  private var token: UUID?
  private let onLog: @MainActor (String, String) -> Void
  private let onWrite: @MainActor (String, String, Data, Data?) -> (Data?, String?)
  private let onRequest: @MainActor (String, String, Data) async throws -> Data
  private let onConnect: () -> Void
  private let onExit: () -> Void

  /// `onRequest` answers a context's request from an extension's view in a window; `onConnect` runs once a new runner is connected,
  /// before any build loads in it.
  init(onLog: @escaping @MainActor (_ folder: String, _ line: String) -> Void, onWrite: @escaping @MainActor (_ folder: String, _ name: String, _ data: Data, _ expected: Data?) -> (Data?, String?), onRequest: @escaping @MainActor (_ folder: String, _ window: String, _ request: Data) async throws -> Data, onConnect: @escaping () -> Void, onExit: @escaping () -> Void) {
    self.onLog = onLog
    self.onWrite = onWrite
    self.onRequest = onRequest
    self.onConnect = onConnect
    self.onExit = onExit
  }

  var isConnected: Bool { connection != nil }

  /// Sends a window's state, or nil once it closed. Nothing is sent while the runner is not running; `onConnect` sends every window
  /// again to the next one.
  func setWindow(id: String, snapshot: Data?) {
    (connection?.remoteObjectProxy as? ExtensionRunnerProtocol)?.setWindow(id: id, snapshot: snapshot)
  }

  func stopTasks(folder: URL) {
    (connection?.remoteObjectProxy as? ExtensionRunnerProtocol)?.stopTasks(folder: folder.path)
  }

  /// Nothing is sent while the runner is not running; the next load carries the capabilities.
  func setCapabilities(folder: URL, capabilities: Set<AppCapability>) {
    (connection?.remoteObjectProxy as? ExtensionRunnerProtocol)?.setCapabilities(folder: folder.path, capabilities: capabilities.map(\.rawValue).sorted())
  }

  /// Hands a native artifact its data files. Nothing is sent while the runner is not running; the loader sends them again before a
  /// build loads in the next one.
  func setFiles(folder: URL, files: RunnerFiles) {
    let encoded: Data

    do {
      encoded = try JSONEncoder().encode(files)
    } catch {
      return log.error("Artifact data for \(folder.path, privacy: .public) not encoded: \(error.localizedDescription, privacy: .public)")
    }

    (connection?.remoteObjectProxy as? ExtensionRunnerProtocol)?.setFiles(folder: folder.path, files: encoded)
  }

  /// Loads a build into the runner, starting the runner first when it is not running. A native artifact's data files go first, so its
  /// first view reads them.
  func load(folder: URL, dylib: URL, symbol: String, generation: Int, capabilities: Set<AppCapability>, prepare: () throws -> RunnerFiles?) async throws -> RunnerContents {
    if connection == nil {
      if starting == nil {
        let token = UUID()
        self.token = token
        starting = Task {
          defer { if self.token == token { starting = nil } }

          try await start(token: token)
        }
      }

      try await starting?.value
    }

    guard let connection else { throw ToolFailure("The extension runner is not running.") }

    let files = try prepare().map { try JSONEncoder().encode($0) }

    return try await withCheckedThrowingContinuation { continuation in
      let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? ExtensionRunnerProtocol

      guard let proxy else { return continuation.resume(throwing: ToolFailure("The extension runner is disconnected.")) }

      // NSXPC calls exactly one of the reply and the error handler.
      proxy.load(folder: folder.path, dylib: dylib.path, symbol: symbol, generation: generation, capabilities: capabilities.map(\.rawValue).sorted(), files: files) { data, failure in
        guard let data else { return continuation.resume(throwing: ToolFailure(failure ?? "The runner did not reply.")) }

        do {
          continuation.resume(returning: try JSONDecoder().decode(RunnerContents.self, from: data))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// Runs one of Claude's tools on a scene in the runner, which owns its views.
  func act(_ action: RunnerAction, on scene: RunnerScene) async throws -> RunnerAnswer {
    guard let connection else { throw ToolFailure("The extension runner is not running.") }

    let encoded = try JSONEncoder().encode(action)

    return try await withCheckedThrowingContinuation { continuation in
      let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? ExtensionRunnerProtocol

      guard let proxy else { return continuation.resume(throwing: ToolFailure("The extension runner is disconnected.")) }

      // NSXPC calls exactly one of the reply and the error handler.
      proxy.act(scene: scene.id, action: encoded) { data, failure in
        guard let data else { return continuation.resume(throwing: ToolFailure(failure ?? "The runner did not reply.")) }

        do {
          continuation.resume(returning: try JSONDecoder().decode(RunnerAnswer.self, from: data))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  private func start(token: UUID) async throws {
    let identity = try await findIdentity()
    // The configuration is not marked Sendable, though nothing here touches it after the call. ExtensionKit calls onInterruption on
    // its own queue, so the closure must not inherit this method's main actor isolation, which would trap.
    nonisolated(unsafe) let configuration = AppExtensionProcess.Configuration(appExtensionIdentity: identity, onInterruption: { @Sendable [weak self] in
      Task { @MainActor in self?.exited(token: token) }
    })
    startedAt = .now
    startedUptime = .now
    let process = try await AppExtensionProcess(configuration: configuration)
    guard self.token == token else {
      process.invalidate()
      throw CancellationError()
    }

    let connection = try process.makeXPCConnection()
    let onLog = onLog
    let onWrite = onWrite
    let onRequest = onRequest

    connection.remoteObjectInterface = NSXPCInterface(with: ExtensionRunnerProtocol.self)
    connection.exportedInterface = NSXPCInterface(with: ExtensionRunnerHostProtocol.self)
    connection.exportedObject = RunnerHost(onLog: { folder, line in Task { @MainActor in onLog(folder, line) } }, onWrite: { [weak self] folder, name, data, expected, reply in
      Task { @MainActor in
        guard self?.token == token else { return reply(nil, "The extension runner has stopped.") }

        let (snapshot, failure) = onWrite(folder, name, data, expected)
        reply(snapshot, failure)
      }
    }, onRequest: { [weak self] folder, window, request, reply in
      Task { @MainActor in
        guard self?.token == token else { return reply(nil, "The extension runner has stopped.") }

        do {
          reply(try await onRequest(folder, window, request), nil)
        } catch {
          reply(nil, error.localizedDescription)
        }
      }
    })
    connection.resume()
    self.process = process
    self.connection = connection
    onConnect()
  }

  private func findIdentity() async throws -> AppExtensionIdentity {
    if let identity { return identity }

    let point = try AppExtensionPoint(identifier: "net.johnsolo.Theseus.extension")
    let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: point)
    guard let found = monitor.identities.first(where: { $0.bundleIdentifier == Self.bundleIdentifier }) else {
      throw ToolFailure("ExtensionKit does not list Theseus's extension runner, \(Self.bundleIdentifier).")
    }

    identity = found
    return found
  }

  private func exited(token: UUID) {
    guard self.token == token else { return }

    stop()
    onExit()
  }

  func stop() {
    token = nil
    starting?.cancel()
    starting = nil
    process?.invalidate()
    process = nil
    connection?.invalidate()
    connection = nil
  }
}

/// Takes what extensions log, the data files they write and their contexts' requests, which arrive off the main thread.
private final class RunnerHost: NSObject, ExtensionRunnerHostProtocol {
  typealias Reply = @Sendable (Data?, String?) -> Void

  private let onLog: @Sendable (String, String) -> Void
  private let onWrite: @Sendable (String, String, Data, Data?, @escaping Reply) -> Void
  private let onRequest: @Sendable (String, String, Data, @escaping Reply) -> Void

  init(onLog: @escaping @Sendable (String, String) -> Void, onWrite: @escaping @Sendable (String, String, Data, Data?, @escaping Reply) -> Void, onRequest: @escaping @Sendable (String, String, Data, @escaping Reply) -> Void) {
    self.onLog = onLog
    self.onWrite = onWrite
    self.onRequest = onRequest
  }

  func log(folder: String, line: String) { onLog(folder, line) }

  func write(folder: String, name: String, data: Data, replacing expected: Data?, reply: @escaping @Sendable (Data?, String?) -> Void) {
    onWrite(folder, name, data, expected, reply)
  }

  func request(folder: String, window: String, request: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
    onRequest(folder, window, request, reply)
  }
}
