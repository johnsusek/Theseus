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
  private let onExit: () -> Void

  init(onLog: @escaping @MainActor (_ folder: String, _ line: String) -> Void, onWrite: @escaping @MainActor (_ folder: String, _ name: String, _ data: Data, _ expected: Data?) -> (Data?, String?), onExit: @escaping () -> Void) {
    self.onLog = onLog
    self.onWrite = onWrite
    self.onExit = onExit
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
  func load(folder: URL, dylib: URL, symbol: String, generation: Int, prepare: () throws -> RunnerFiles?) async throws -> RunnerContents {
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
      proxy.load(folder: folder.path, dylib: dylib.path, symbol: symbol, generation: generation, files: files) { data, failure in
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

    connection.remoteObjectInterface = NSXPCInterface(with: ExtensionRunnerProtocol.self)
    connection.exportedInterface = NSXPCInterface(with: ExtensionRunnerHostProtocol.self)
    connection.exportedObject = RunnerHost(onLog: { folder, line in Task { @MainActor in onLog(folder, line) } }, onWrite: { [weak self] folder, name, data, expected, reply in
      Task { @MainActor in
        guard self?.token == token else { return reply(nil, "The extension runner has stopped.") }

        let (snapshot, failure) = onWrite(folder, name, data, expected)
        reply(snapshot, failure)
      }
    })
    connection.resume()
    self.process = process
    self.connection = connection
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

/// Takes what extensions log and the data files native artifacts write, which arrive off the main thread.
private final class RunnerHost: NSObject, ExtensionRunnerHostProtocol {
  private let onLog: @Sendable (String, String) -> Void
  private let onWrite: @Sendable (String, String, Data, Data?, @escaping @Sendable (Data?, String?) -> Void) -> Void

  init(onLog: @escaping @Sendable (String, String) -> Void, onWrite: @escaping @Sendable (String, String, Data, Data?, @escaping @Sendable (Data?, String?) -> Void) -> Void) {
    self.onLog = onLog
    self.onWrite = onWrite
  }

  func log(folder: String, line: String) { onLog(folder, line) }

  func write(folder: String, name: String, data: Data, replacing expected: Data?, reply: @escaping @Sendable (Data?, String?) -> Void) {
    onWrite(folder, name, data, expected, reply)
  }
}
