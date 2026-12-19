import ExtensionFoundation
import ExtensionKit
import Foundation
import TheseusCore

/// Theseus's connection to one runner of the pool, a sandboxed process that runs one artifact's code. It starts the process on first
/// use, loads builds into it and says when it exits; ExtensionKit reports any exit, a crash or not, the same way. Everything the
/// process sends is taken as coming from the artifact the pool gave it, whatever folder the message names.
@MainActor
final class ExtensionRunner {
  static let buildCache = URL.cachesDirectory.appending(path: "net.johnsolo.Theseus/Extensions", directoryHint: .isDirectory)

  let slot: Int
  var bundleIdentifier: String { "net.johnsolo.Theseus.runner.\(slot)" }
  private var stagedBuilds: URL { Self.buildCache.appending(path: "slot-\(slot)", directoryHint: .isDirectory) }
  /// This slot's runner appex. ExtensionKit finds it once LaunchServices has registered the app.
  private(set) var identity: AppExtensionIdentity?
  private var process: AppExtensionProcess?
  private var connection: NSXPCConnection?
  private var starting: Task<Void, Error>?
  private var token: UUID?
  private var containerFolder: String?
  private let host: RunnerHostCalls

  init(slot: Int, host: RunnerHostCalls) {
    self.slot = slot
    self.host = host
  }

  var isConnected: Bool { connection != nil }

  private var proxy: ExtensionRunnerProtocol? { connection?.remoteObjectProxy as? ExtensionRunnerProtocol }

  /// Sends a window's state, or nil once it closed. Nothing is sent while the runner is not running.
  func setWindow(id: String, snapshot: Data?) { proxy?.setWindow(id: id, snapshot: snapshot) }

  /// Nothing is sent while the runner is not running; the next load carries the capabilities.
  func setCapabilities(folder: URL, capabilities: Set<AppCapability>) {
    proxy?.setCapabilities(folder: folder.path, capabilities: capabilities.map(\.rawValue).sorted())
  }

  /// Hands the artifact its data files. Nothing is sent while the runner is not running; the loader sends them again before a build
  /// loads in the next one.
  func setFiles(folder: URL, files: Data) { proxy?.setFiles(folder: folder.path, files: files) }

  /// Loads a build into the runner, starting the runner first when it is not running. The artifact's data files go first, so its
  /// first view reads them.
  func load(folder: URL, dylib: URL, symbol: String, generation: Int, capabilities: Set<AppCapability>, prepare: () async throws -> Data) async throws -> RunnerContents {
    var attempt = 0

    while true {
      do {
        return try await loadOnce(folder: folder, dylib: dylib, symbol: symbol, generation: generation, capabilities: capabilities, prepare: prepare)
      } catch let failure as ToolFailure where failure.errorDescription == runnerHoldsAnotherArtifact && attempt < 5 {
        // The process is exiting; a new one starts once ExtensionKit has seen it go.
        attempt += 1
        log.info("Runner \(self.slot) held another artifact; starting a new process")
        stop()
        try await Task.sleep(for: .milliseconds(300 * attempt))
      }
    }
  }

  private func loadOnce(folder: URL, dylib: URL, symbol: String, generation: Int, capabilities: Set<AppCapability>, prepare: () async throws -> Data) async throws -> RunnerContents {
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

    guard let connection else { throw ToolFailure("The artifact's runner is not running.") }

    let files = try await prepare()
    guard self.connection === connection else { throw CancellationError() }

    // The sandbox quarantines executables it creates, so the host stages the compiler's output.
    let staged = stagedBuilds.appending(path: "\(generation)-\(UUID().uuidString).dylib")
    defer {
      do {
        try removeBuildCopy(staged)
      } catch {
        log.error("Could not remove a runner build copy: \(error.localizedDescription, privacy: .public)")
      }
    }

    try FileManager.default.copyItem(at: dylib, to: staged)
    let wipe = containerFolder != folder.path
    // A failed or interrupted load can have already written into the container.
    if wipe { containerFolder = nil }

    let contents: RunnerContents

    do {
      contents = try await withCheckedThrowingContinuation { continuation in
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? ExtensionRunnerProtocol

        guard let proxy else { return continuation.resume(throwing: ToolFailure("The artifact's runner is disconnected.")) }

        // NSXPC calls exactly one of the reply and the error handler.
        proxy.load(folder: folder.path, dylib: staged.path, symbol: symbol, generation: generation, capabilities: capabilities.map(\.rawValue).sorted(), wipe: wipe, files: files) { data, failure in
          guard let data else { return continuation.resume(throwing: ToolFailure(failure ?? "The runner did not reply.")) }

          do {
            continuation.resume(returning: try JSONDecoder().decode(RunnerContents.self, from: data))
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    } catch {
      guard self.connection === connection else { throw CancellationError() }

      throw error
    }

    guard self.connection === connection else { throw CancellationError() }

    containerFolder = folder.path
    return contents
  }

  /// Runs one of Claude's tools on a scene in the runner, which owns its views.
  func act(_ action: RunnerAction, on scene: RunnerScene) async throws -> RunnerAnswer {
    guard let connection else { throw ToolFailure("The artifact's runner is not running.") }

    let encoded = try JSONEncoder().encode(action)

    return try await withCheckedThrowingContinuation { continuation in
      let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in continuation.resume(throwing: error) } as? ExtensionRunnerProtocol

      guard let proxy else { return continuation.resume(throwing: ToolFailure("The artifact's runner is disconnected.")) }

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
    try removeBuildCopy(stagedBuilds)
    try FileManager.default.createDirectory(at: stagedBuilds, withIntermediateDirectories: true)

    let identity = try await findIdentity()
    // The configuration is not marked Sendable, though nothing here touches it after the call. ExtensionKit calls onInterruption on
    // its own queue, so the closure must not inherit this method's main actor isolation, which would trap.
    nonisolated(unsafe) let configuration = AppExtensionProcess.Configuration(appExtensionIdentity: identity, onInterruption: { @Sendable [weak self] in
      Task { @MainActor in self?.exited(token: token) }
    })
    let process = try await AppExtensionProcess(configuration: configuration)
    guard self.token == token else {
      process.invalidate()
      throw CancellationError()
    }

    let connection = try process.makeXPCConnection()
    let host = host
    let current: @MainActor @Sendable () -> Bool = { [weak self] in self?.token == token }

    connection.remoteObjectInterface = NSXPCInterface(with: ExtensionRunnerProtocol.self)
    connection.exportedInterface = NSXPCInterface(with: ExtensionRunnerHostProtocol.self)
    connection.exportedObject = RunnerHost(slot: slot, host: host, current: current)
    connection.resume()
    self.process = process
    self.connection = connection
    host.connected(slot)
  }

  private func findIdentity() async throws -> AppExtensionIdentity {
    if let identity { return identity }

    let point = try AppExtensionPoint(identifier: "net.johnsolo.Theseus.extension")
    let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: point)
    guard let found = monitor.identities.first(where: { $0.bundleIdentifier == bundleIdentifier }) else {
      throw ToolFailure("ExtensionKit does not list Theseus's artifact runner, \(bundleIdentifier).")
    }

    identity = found
    return found
  }

  private func exited(token: UUID) {
    guard self.token == token else { return }

    stop()
    host.exited(slot)
  }

  /// Ends the process. Its exit then reports nothing, since Theseus asked for it.
  func stop() {
    token = nil
    starting?.cancel()
    starting = nil
    process?.invalidate()
    process = nil
    connection?.invalidate()
    connection = nil

    do {
      try removeBuildCopy(stagedBuilds)
    } catch {
      log.error("Could not clear runner \(self.slot)'s build folder: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func removeBuildCopy(_ url: URL) throws {
    do {
      try FileManager.default.removeItem(at: url)
    } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {}
  }
}

/// What a runner's process may ask of Theseus, answered for the artifact its slot holds.
struct RunnerHostCalls: Sendable {
  var log: @MainActor @Sendable (_ slot: Int, _ line: String) -> Void
  var write: @MainActor @Sendable (_ slot: Int, _ name: String, _ data: Data, _ expected: Data?) async -> (Data?, String?)
  var request: @MainActor @Sendable (_ slot: Int, _ window: String, _ request: Data) async throws -> Data
  /// A new process connected, before any build loads in it.
  var connected: @MainActor @Sendable (_ slot: Int) -> Void
  /// The process exited without Theseus asking.
  var exited: @MainActor @Sendable (_ slot: Int) -> Void
}

/// Takes what an artifact logs, the data files it writes and its context's requests, which arrive off the main thread. Calls from a
/// process the slot has since let go of are refused.
private final class RunnerHost: NSObject, ExtensionRunnerHostProtocol {
  private let slot: Int
  private let host: RunnerHostCalls
  private let current: @MainActor @Sendable () -> Bool

  init(slot: Int, host: RunnerHostCalls, current: @escaping @MainActor @Sendable () -> Bool) {
    self.slot = slot
    self.host = host
    self.current = current
  }

  func log(line: String) {
    Task { @MainActor [slot, host, current] in
      guard current() else { return }

      host.log(slot, line)
    }
  }

  func write(name: String, data: Data, replacing expected: Data?, reply: @escaping @Sendable (Data?, String?) -> Void) {
    Task { @MainActor [slot, host, current] in
      guard current() else { return reply(nil, "The artifact's runner has stopped.") }

      let (change, failure) = await host.write(slot, name, data, expected)
      reply(change, failure)
    }
  }

  func request(window: String, request: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
    Task { @MainActor [slot, host, current] in
      guard current() else { return reply(nil, "The artifact's runner has stopped.") }

      do {
        reply(try await host.request(slot, window, request), nil)
      } catch {
        reply(nil, error.localizedDescription)
      }
    }
  }
}
