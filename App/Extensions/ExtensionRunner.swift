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
  private let onWrite: @MainActor (String, String, Data) -> Void
  private let onExit: () -> Void

  init(onLog: @escaping @MainActor (_ folder: String, _ line: String) -> Void, onWrite: @escaping @MainActor (_ folder: String, _ name: String, _ data: Data) -> Void, onExit: @escaping () -> Void) {
    self.onLog = onLog
    self.onWrite = onWrite
    self.onExit = onExit
  }

  /// Hands a native artifact its data files. Nothing is sent while the runner is not running; the loader sends them again before a
  /// build loads in the next one.
  func setFiles(folder: URL, files: [String: Data]) {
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
  func load(folder: URL, dylib: URL, symbol: String, generation: Int, files: [String: Data]?) async throws -> RunnerContents {
    if connection == nil {
      let task = starting ?? Task { try await start() }

      starting = task
      defer { starting = nil }
      try await task.value
    }

    guard let connection else { throw ToolFailure("The extension runner is not running.") }

    if let files { setFiles(folder: folder, files: files) }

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
    let onWrite = onWrite

    connection.remoteObjectInterface = NSXPCInterface(with: ExtensionRunnerProtocol.self)
    connection.exportedInterface = NSXPCInterface(with: ExtensionRunnerHostProtocol.self)
    connection.exportedObject = RunnerHost(onLog: { folder, line in Task { @MainActor in onLog(folder, line) } }, onWrite: { folder, name, data in Task { @MainActor in onWrite(folder, name, data) } })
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

/// Takes what extensions log and the data files native artifacts write, which arrive off the main thread.
private final class RunnerHost: NSObject, ExtensionRunnerHostProtocol {
  private let onLog: @Sendable (String, String) -> Void
  private let onWrite: @Sendable (String, String, Data) -> Void

  init(onLog: @escaping @Sendable (String, String) -> Void, onWrite: @escaping @Sendable (String, String, Data) -> Void) {
    self.onLog = onLog
    self.onWrite = onWrite
  }

  func log(folder: String, line: String) { onLog(folder, line) }

  func write(folder: String, name: String, data: Data) { onWrite(folder, name, data) }
}
