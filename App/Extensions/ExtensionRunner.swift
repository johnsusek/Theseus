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
  private var process: AppExtensionProcess?
  private var connection: NSXPCConnection?
  private var starting: Task<Void, Error>?
  private let onLog: @MainActor (String, String) -> Void
  private let onExit: () -> Void

  init(onLog: @escaping @MainActor (_ folder: String, _ line: String) -> Void, onExit: @escaping () -> Void) {
    self.onLog = onLog
    self.onExit = onExit
  }

  /// Loads a build into the runner, starting the runner first when it is not running.
  func load(folder: URL, dylib: URL, symbol: String, generation: Int) async throws -> RunnerContents {
    if connection == nil {
      let task = starting ?? Task { try await start() }

      starting = task
      defer { starting = nil }
      try await task.value
    }

    guard let connection else { throw ToolFailure("The extension runner is not running.") }

    return try await withCheckedThrowingContinuation { continuation in
      let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? ExtensionRunnerProtocol

      // NSXPC calls exactly one of the reply and the error handler.
      proxy?.load(folder: folder.path, dylib: dylib.path, symbol: symbol, generation: generation) { data, failure in
        guard let data else { return continuation.resume(throwing: ToolFailure(failure ?? "The runner did not reply.")) }

        do {
          continuation.resume(returning: try JSONDecoder().decode(RunnerContents.self, from: data))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  private func start() async throws {
    let identity = try await findIdentity()
    // The configuration is not marked Sendable, though nothing here touches it after the call. ExtensionKit calls onInterruption on
    // its own queue, so the closure must not inherit this method's main actor isolation, which would trap.
    nonisolated(unsafe) let configuration = AppExtensionProcess.Configuration(appExtensionIdentity: identity, onInterruption: { @Sendable [weak self] in
      Task { @MainActor in self?.exited() }
    })
    let process = try await AppExtensionProcess(configuration: configuration)
    let connection = try process.makeXPCConnection()
    let onLog = onLog

    connection.remoteObjectInterface = NSXPCInterface(with: ExtensionRunnerProtocol.self)
    connection.exportedInterface = NSXPCInterface(with: ExtensionRunnerHostProtocol.self)
    connection.exportedObject = RunnerHost { folder, line in Task { @MainActor in onLog(folder, line) } }
    connection.resume()
    self.process = process
    self.connection = connection
    startedAt = .now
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

  private func exited() {
    guard let process else { return }

    process.invalidate()
    self.process = nil
    connection?.invalidate()
    connection = nil
    onExit()
  }
}

/// Takes what extensions log, which arrives off the main thread.
private final class RunnerHost: NSObject, ExtensionRunnerHostProtocol {
  private let onLog: @Sendable (String, String) -> Void

  init(onLog: @escaping @Sendable (String, String) -> Void) { self.onLog = onLog }

  func log(folder: String, line: String) { onLog(folder, line) }
}
