import Darwin
import ExtensionFoundation
import ExtensionKit
import Foundation
import TheseusCore
import TheseusStorage

/// Theseus's connection to one runner of the pool, a sandboxed process that runs one artifact's code. It starts the process on first
/// use, loads builds into it and says when it exits; ExtensionKit reports any exit, a crash or not, the same way. Everything the
/// process sends is taken as coming from the artifact the pool gave it.
@MainActor
final class ExtensionRunner {
  static let buildCache = AppPaths.caches.appending(path: "Extensions", directoryHint: .isDirectory)
  static let moduleCache = AppPaths.caches.appending(path: "ExtensionModules", directoryHint: .isDirectory)

  let slot: Int
  var bundleIdentifier: String { "net.johnsolo.Theseus.runner.\(slot)" }
  private var stagedBuilds: URL { Self.buildCache.appending(path: "slot-\(slot)", directoryHint: .isDirectory) }
  /// This slot's runner appex. ExtensionKit finds it once LaunchServices has registered the app.
  private(set) var identity: AppExtensionIdentity?
  private var process: AppExtensionProcess?
  private var connection: NSXPCConnection?
  private var activeAttempt: UUID?
  private var peer: RunnerProcessIdentity?
  private var retired: RunnerProcessIdentity?
  private var starting: Task<Void, Error>?
  private var token: UUID?
  private var containerArtifact: String?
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
    proxy?.setCapabilities(artifact: LocalArtifact.id(for: folder), capabilities: capabilities.map(\.rawValue).sorted())
  }

  /// Hands the artifact the data files that changed. Nothing is sent while the runner is not running; the loader sends every file
  /// before a build loads in the next one.
  func setFileChanges(folder: URL, changes: Data) { proxy?.setFileChanges(artifact: LocalArtifact.id(for: folder), changes: changes) }

  /// The encoded load report of the collections the artifact's views have read.
  func loadReport(folder: URL) async throws -> Data {
    guard let connection else { throw ToolFailure("The artifact's runner is not running.") }

    let artifact = LocalArtifact.id(for: folder)
    let data = try await reply(from: connection, within: .seconds(10)) { proxy, reply in proxy.loadReport(artifact: artifact, reply: reply) }
    guard data.count <= 1 << 20 else { throw ToolFailure("The load report is larger than 1 MB.") }

    return data
  }

  /// Loads a build into the runner, starting the runner first when it is not running. The artifact's data files go first, so its
  /// first view reads them.
  func load(folder: URL, dylib: URL, symbol: String, generation: Int, capabilities: Set<AppCapability>, drafts: Data?, prepare: () async throws -> Data) async throws -> RunnerContents {
    if connection == nil {
      if starting == nil {
        let token = UUID()
        self.token = token
        starting = Task {
          defer { if self.token == token { starting = nil } }

          try await start()
        }
      }

      try await starting?.value
    }

    // The start succeeded, so no connection means the pool stopped the runner since, which is no fault of the build.
    guard let connection else { throw CancellationError() }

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
    let artifact = LocalArtifact.id(for: folder)
    let wipe = containerArtifact != artifact
    // A failed or interrupted load can have already written into the container.
    if wipe { containerArtifact = nil }

    let capabilityNames = capabilities.map(\.rawValue).sorted()
    let data = try await reply(from: connection, within: .seconds(20)) { proxy, reply in
      proxy.load(artifact: artifact, dylib: staged.path, symbol: symbol, generation: generation, capabilities: capabilityNames, wipe: wipe, files: files, drafts: drafts, reply: reply)
    }
    guard data.count <= RunnerContents.replyLimit else { throw ToolFailure("The app declared too many tabs or lists.") }

    let contents = try JSONDecoder().decode(RunnerContents.self, from: data)
    guard contents.isValid else { throw ToolFailure("The app declared invalid tabs or lists.") }

    containerArtifact = artifact
    return contents
  }

  /// Runs one of Claude's tools on a scene in the runner, which owns its views.
  func act(_ action: RunnerAction, on scene: RunnerScene) async throws -> RunnerAnswer {
    guard let connection else { throw ToolFailure("The artifact's runner is not running.") }

    let encoded = try JSONEncoder().encode(action)
    let data = try await reply(from: connection, within: .seconds(10)) { proxy, reply in
      proxy.act(scene: scene.id, action: encoded, reply: reply)
    }

    // A read of a large scene or a picture of a large tab stays well under this.
    guard data.count <= 32 << 20 else { throw ToolFailure("The runner's reply is larger than 32 MB.") }

    // The copied text is at most 64 KB, which JSON escaping can grow several times over.
    if case .copySelection = action, data.count > RunnerContents.replyLimit * 2 {
      throw ToolFailure("The clipboard reply is larger than 512 KB.")
    }

    return try JSONDecoder().decode(RunnerAnswer.self, from: data)
  }

  private struct ReplyTimeout: LocalizedError {
    var errorDescription: String? { "The artifact's runner did not respond. Restart the artifact to try again." }
  }

  private func reply(
    from connection: NSXPCConnection, within timeout: Duration,
    send: (_ proxy: ExtensionRunnerProtocol, _ reply: @escaping @Sendable (Data?, String?) -> Void) -> Void
  ) async throws -> Data {
    try Task.checkCancellation()
    guard let attempt = activeAttempt else { throw CancellationError() }

    let (stream, result) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let deadline = Task {
      do {
        try await Task.sleep(for: timeout)
        result.finish(throwing: ReplyTimeout())
      } catch {}
    }
    defer { deadline.cancel() }

    let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
      result.finish(throwing: error)
    } as? ExtensionRunnerProtocol
    guard let proxy else { throw ToolFailure("The artifact's runner is disconnected.") }

    send(proxy) { data, failure in
      guard let data else { return result.finish(throwing: ToolFailure(failure ?? "The runner did not reply.")) }

      result.yield(data)
      result.finish()
    }

    var iterator = stream.makeAsyncIterator()

    do {
      guard let data = try await iterator.next() else { throw CancellationError() }
      try Task.checkCancellation()
      guard self.connection === connection else { throw CancellationError() }

      return data
    } catch {
      guard self.connection === connection else { throw CancellationError() }

      if error is ReplyTimeout || error is CancellationError {
        let reason = error is ReplyTimeout ? "The artifact's runner did not respond." : "An in-progress runner call was cancelled."
        host.log(slot, reason)
        exited(attempt: attempt)
      }

      throw error
    }
  }

  private func start() async throws {
    try removeBuildCopy(stagedBuilds)
    try FileManager.default.createDirectory(at: stagedBuilds, withIntermediateDirectories: true)

    let identity = try await findIdentity()
    for _ in 0..<5 {
      if let retired {
        try await retired.waitForExit()
        try Task.checkCancellation()
        self.retired = nil
      }

      try Task.checkCancellation()
      let attempt = UUID()
      // ExtensionKit calls onInterruption on its own queue, outside the main actor.
      nonisolated(unsafe) let configuration = AppExtensionProcess.Configuration(appExtensionIdentity: identity, onInterruption: { @Sendable [weak self] in
        Task { @MainActor in self?.exited(attempt: attempt) }
      })
      let launchedAfter = RunnerProcessIdentity.now
      let process = try await AppExtensionProcess(configuration: configuration)
      var accepted = false
      defer { if !accepted { process.invalidate() } }

      try Task.checkCancellation()
      let connection = try process.makeXPCConnection()
      defer { if !accepted { connection.invalidate() } }

      connection.remoteObjectInterface = NSXPCInterface(with: ExtensionRunnerProtocol.self)
      connection.exportedInterface = NSXPCInterface(with: ExtensionRunnerHostProtocol.self)
      let current: @MainActor @Sendable () -> Bool = { [weak self] in
        guard let self, activeAttempt == attempt, let peer else { return false }

        return self.connection?.processIdentifier == peer.pid && peer.isAlive
      }
      connection.exportedObject = RunnerHost(slot: slot, host: host, current: current) { [weak self] in
        guard current(), let self else { return }

        self.host.log(self.slot, "The app stopped because its runner exceeded the host message limits.")
        self.exited(attempt: attempt)
      }
      connection.resume()

      // Establish the transport before reading its kernel-supplied PID. The probe carries no artifact data.
      if connection.processIdentifier <= 0 {
        // XPC calls the handler on its own queue when the process dies during the probe, so it must not be main-actor isolated.
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in } as? ExtensionRunnerProtocol
        proxy?.probe(reply: {})
      }

      let deadline = ContinuousClock.now + .seconds(2)

      while connection.processIdentifier <= 0, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }

      try Task.checkCancellation()

      guard let peer = RunnerProcessIdentity(pid: connection.processIdentifier) else {
        throw ToolFailure("The artifact's runner process could not be identified.")
      }

      guard peer.started >= launchedAfter else {
        retired = peer
        peer.kill()
        continue
      }

      accepted = true
      activeAttempt = attempt
      self.peer = peer
      self.process = process
      self.connection = connection
      host.connected(slot)
      return
    }

    throw ToolFailure("ExtensionKit did not start a fresh artifact runner.")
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

  private func exited(attempt: UUID) {
    guard activeAttempt == attempt else { return }

    stop()
    host.exited(slot)
  }

  /// Ends the process. Its exit then reports nothing, since Theseus asked for it.
  func stop() {
    token = nil
    activeAttempt = nil
    starting?.cancel()
    starting = nil

    if let peer {
      retired = peer
      peer.kill()
      self.peer = nil
    }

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

/// The kernel's PID and start time identify a process even when ExtensionKit reuses it or macOS recycles its PID.
private struct RunnerProcessIdentity: Equatable {
  let pid: pid_t
  let started: UInt64

  static var now: UInt64 { clock_gettime_nsec_np(CLOCK_REALTIME) / 1_000 }
  var isAlive: Bool { Self(pid: pid) == self }

  init?(pid: pid_t) {
    guard pid > 0 else { return nil }

    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }

    self.pid = pid
    started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
  }

  func kill() {
    guard isAlive, Darwin.kill(pid, SIGKILL) == -1, errno != ESRCH else { return }

    log.error("Could not terminate runner process \(pid): errno \(errno)")
  }

  func waitForExit() async throws {
    let deadline = ContinuousClock.now + .seconds(2)

    while isAlive {
      guard ContinuousClock.now < deadline else { throw ToolFailure("The previous artifact runner did not exit.") }

      try await Task.sleep(for: .milliseconds(20))
    }
  }
}

/// What a runner's process may ask of Theseus, answered for the artifact its slot holds.
struct RunnerHostCalls: Sendable {
  var log: @MainActor @Sendable (_ slot: Int, _ line: String) -> Void
  /// Writes a data file, or with nil data removes a record.
  var write: @MainActor @Sendable (_ slot: Int, _ name: String, _ data: Data?, _ expected: Data?) async -> (Data?, String?)
  var keepDrafts: @MainActor @Sendable (_ slot: Int, _ drafts: Data) -> Void
  var request: @MainActor @Sendable (_ slot: Int, _ window: String, _ request: Data) async throws -> Data
  /// A new process connected, before any build loads in it.
  var connected: @MainActor @Sendable (_ slot: Int) -> Void
  /// The process exited without Theseus asking.
  var exited: @MainActor @Sendable (_ slot: Int) -> Void
}

/// Takes what an artifact logs, the data files it writes and its context's requests, which arrive off the main thread. Calls from a
/// process the slot has since let go of are refused. An app's process gets the same, with its hello.
class RunnerHost: NSObject, ExtensionRunnerHostProtocol {
  private let slot: Int
  private let host: RunnerHostCalls
  private let current: @MainActor @Sendable () -> Bool
  private let overloaded: @MainActor @Sendable () -> Void
  private let gate = RunnerMessageGate()

  init(slot: Int, host: RunnerHostCalls, current: @escaping @MainActor @Sendable () -> Bool, overloaded: @escaping @MainActor @Sendable () -> Void) {
    self.slot = slot
    self.host = host
    self.current = current
    self.overloaded = overloaded
  }

  func log(line: String) {
    guard admit(line.utf8.count <= 8 << 10) else { return }

    Task { @MainActor [slot, host, current, gate] in
      defer { gate.finish() }
      guard current() else { return }

      host.log(slot, line)
    }
  }

  func write(name: String, data: Data, replacing expected: Data?, reply: @escaping @Sendable (Data?, String?) -> Void) { change(name, data, expected, reply) }

  func remove(name: String, replacing expected: Data?, reply: @escaping @Sendable (Data?, String?) -> Void) { change(name, nil, expected, reply) }

  private func change(_ name: String, _ data: Data?, _ expected: Data?, _ reply: @escaping @Sendable (Data?, String?) -> Void) {
    guard admit(name.utf8.count <= 255 && (data?.count ?? 0) <= ArtifactRoutes.fileLimit && (expected?.count ?? 0) <= ArtifactRoutes.fileLimit) else {
      return reply(nil, "The app exceeded its runner write limits.")
    }

    Task { @MainActor [slot, host, current, gate] in
      defer { gate.finish() }
      guard current() else { return reply(nil, "The artifact's runner has stopped.") }

      let (change, failure) = await host.write(slot, name, data, expected)
      reply(change, failure)
    }
  }

  /// Room for a draft and its expected value for every data file, as base64 JSON.
  private static let draftsLimit = 32 << 20

  func keepDrafts(drafts: Data) {
    guard admit(drafts.count <= Self.draftsLimit) else { return }

    Task { @MainActor [slot, host, current, gate] in
      defer { gate.finish() }
      guard current() else { return }

      host.keepDrafts(slot, drafts)
    }
  }

  func request(window: String, request: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
    guard admit(window.utf8.count <= 64 && request.count <= 1 << 20) else {
      return reply(nil, "The app exceeded its runner request limits.")
    }

    Task { @MainActor [slot, host, current, gate] in
      defer { gate.finish() }
      guard current() else { return reply(nil, "The artifact's runner has stopped.") }

      do {
        reply(try await host.request(slot, window, request), nil)
      } catch {
        reply(nil, error.localizedDescription)
      }
    }
  }

  private func admit(_ valid: Bool) -> Bool {
    switch gate.admit(valid) {
    case .accepted: return true
    case .rejected: return false
    case .stop:
      Task { @MainActor [overloaded] in overloaded() }
      return false
    }
  }
}

private final class RunnerMessageGate: @unchecked Sendable {
  enum Admission { case accepted, rejected, stop }

  private let lock = NSLock()
  private var window = ContinuousClock.now
  private var count = 0
  private var pending = 0
  private var rejected = 0
  private var stopped = false

  func admit(_ valid: Bool) -> Admission {
    lock.lock()
    defer { lock.unlock() }

    guard !stopped else { return .rejected }

    let now = ContinuousClock.now

    if window.duration(to: now) >= .seconds(1) {
      window = now
      count = 0
      rejected = 0
    }

    guard valid, count < 64, pending < 16 else {
      rejected += 1
      guard rejected >= 128 else { return .rejected }

      stopped = true
      return .stop
    }

    count += 1
    pending += 1
    return .accepted
  }

  func finish() {
    lock.lock()
    pending -= 1
    lock.unlock()
  }
}
