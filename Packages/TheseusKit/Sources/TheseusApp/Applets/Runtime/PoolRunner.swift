import Darwin
import ExtensionFoundation
import Foundation
import TheseusCore
import TheseusStorage
import UniformTypeIdentifiers

/// Theseus's connection to one runner of the pool, a sandboxed process that runs one applet's code. It starts the process on first
/// use, loads builds into it and says when it exits; ExtensionKit reports any exit, a crash or not, the same way. Everything the
/// process sends is taken as coming from the applet the pool gave it.
@MainActor
final class PoolRunner {
  static let buildCache = AppPaths.caches.appending(path: "Applets", directoryHint: .isDirectory)
  static let moduleCache = AppPaths.caches.appending(path: "AppletModules", directoryHint: .isDirectory)

  let slot: Int
  var bundleIdentifier: String { "net.johnsolo.Theseus.runner.\(slot)" }
  private var stagedBuilds: URL { Self.buildCache.appending(path: "slot-\(slot)", directoryHint: .isDirectory) }
  /// This slot's runner appex. ExtensionKit finds it once LaunchServices has registered Theseus.
  private(set) var identity: AppExtensionIdentity?
  private var process: AppExtensionProcess?
  private var connection: NSXPCConnection?
  private var activeAttempt: UUID?
  private var peer: RunnerProcessIdentity?
  private var retired: RunnerProcessIdentity?
  private var starting: Task<Void, Error>?
  private var token: UUID?
  private var containerApplet: String?
  private let host: RunnerHostCalls

  init(slot: Int, host: RunnerHostCalls) {
    self.slot = slot
    self.host = host
  }

  var isConnected: Bool { connection != nil }

  /// Nothing is sent while the runner is not running, which has no contexts then.
  func closeWindow(id: String) { connection?.post(.closeWindow(id: id)) }

  /// Nothing is sent while the runner is not running; the next load carries the capabilities.
  func setCapabilities(folder: URL, capabilities: Set<AppletCapability>) {
    connection?.post(.setCapabilities(applet: Library.Item.id(for: folder), capabilities: capabilities.forRunner))
  }

  /// Hands the applet the data files that changed. Nothing is sent while the runner is not running; the runtime sends every file
  /// before a build loads in the next one.
  func setFileChanges(folder: URL, changes: Data) { connection?.post(.setFileChanges(applet: Library.Item.id(for: folder), changes: changes)) }

  /// Loads a build into the runner, starting the runner first when it is not running. The applet's data files go first, so its
  /// first view reads them.
  func load(folder: URL, dylib: URL, symbol: String, generation: Int, capabilities: Set<AppletCapability>, drafts: Data?, prepare: () async throws -> Data) async throws -> RunnerContents {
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
    let applet = Library.Item.id(for: folder)
    let wipe = containerApplet != applet
    // A failed or interrupted load can have already written into the container.
    if wipe { containerApplet = nil }

    let load = RunnerLoad(applet: applet, dylib: staged.path, symbol: symbol, generation: generation, capabilities: capabilities.forRunner, wipe: wipe, files: files, drafts: drafts)
    let contents = try JSONDecoder().decode(RunnerContents.self, from: await call(.load(load), on: connection))
    guard contents.isValid else { throw ToolFailure("The applet declared invalid tabs.") }

    containerApplet = applet
    return contents
  }

  /// Runs one of Claude's tools on a scene in the runner, which owns its views.
  func act(_ action: RunnerAction, on scene: RunnerScene) async throws -> RunnerAnswer {
    guard let connection else { throw ToolFailure("The applet's runner is not running.") }

    return try JSONDecoder().decode(RunnerAnswer.self, from: await call(.act(scene: scene.id, action: action), on: connection))
  }

  /// The types the applet takes from a drag of `dragged` files at a point of the scene, empty for any and nil for none. An applet too busy
  /// to answer takes nothing, and is not stopped for it, since a drag may only pass over its tab.
  func dropTypes(at point: CGPoint, dragged: [UTType], on scene: RunnerScene) async throws -> [UTType]? {
    guard let connection else { return nil }

    let reply = try await connection.reply(to: .dropTypes(scene: scene.id, x: point.x, y: point.y, dragged: Array(Set(dragged.map(\.identifier)))))
    guard let identifiers = try JSONDecoder().decode([String]?.self, from: reply) else { return nil }

    let types = identifiers.compactMap { UTType($0) }
    // Types this Mac does not know must not read as an empty list, which takes any file.
    return types.isEmpty && !identifiers.isEmpty ? nil : types
  }

  func endDrag(on scene: RunnerScene) { connection?.post(.endDrag(scene: scene.id)) }

  /// Hands dropped files to the applet's view at a point of the scene.
  func drop(_ files: [PickedFile], at point: CGPoint, on scene: RunnerScene) async throws {
    guard let connection else { throw ToolFailure("The applet's runner is not running.") }

    _ = try await connection.reply(to: .drop(scene: scene.id, x: point.x, y: point.y, files: files))
  }

  /// Makes a call of this process, which is stopped when the call times out or the wait for it is cancelled. A reply that arrives after
  /// the slot moved to another process is dropped.
  private func call(_ call: RunnerCall, on connection: NSXPCConnection) async throws -> Data {
    try Task.checkCancellation()
    guard let attempt = activeAttempt else { throw CancellationError() }

    do {
      let data = try await connection.reply(to: call)
      try Task.checkCancellation()
      guard self.connection === connection else { throw CancellationError() }

      return data
    } catch {
      guard self.connection === connection else { throw CancellationError() }

      if error is RunnerTimeout || error is CancellationError {
        host.log(slot, error is RunnerTimeout ? "The applet's runner did not respond." : "An in-progress runner call was cancelled.")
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
      repairContainer()
      let attempt = UUID()
      // ExtensionKit calls onInterruption on its own queue, outside the main actor.
      nonisolated(unsafe) let configuration = AppExtensionProcess.Configuration(appExtensionIdentity: identity, onInterruption: { @Sendable [weak self] in
        Task { @MainActor in self?.exited(attempt: attempt) }
      })
      let launchedAfter = RunnerProcessIdentity.now
      let process: AppExtensionProcess

      do {
        process = try await AppExtensionProcess(configuration: configuration)
      } catch {
        try Task.checkCancellation()
        throw RunnerLaunchFailure(reason: error.localizedDescription)
      }

      var accepted = false
      defer { if !accepted { process.invalidate() } }

      try Task.checkCancellation()
      let connection: NSXPCConnection

      do {
        connection = try process.makeXPCConnection()
      } catch {
        throw RunnerLaunchFailure(reason: error.localizedDescription)
      }

      defer { if !accepted { connection.invalidate() } }

      connection.remoteObjectInterface = NSXPCInterface(with: AppletRunnerProtocol.self)
      connection.exportedInterface = NSXPCInterface(with: AppletRunnerHostProtocol.self)
      let current: @MainActor @Sendable () -> Bool = { [weak self] in
        guard let self, activeAttempt == attempt, let peer else { return false }

        return self.connection?.processIdentifier == peer.pid && peer.isAlive
      }
      connection.exportedObject = RunnerHost(slot: slot, host: host, current: current) { [weak self] in
        guard current(), let self else { return }

        self.host.log(self.slot, "The applet stopped because its runner exceeded the host message limits.")
        self.exited(attempt: attempt)
      }
      connection.resume()

      // Establish the transport before reading its kernel-supplied PID. The probe carries no applet data.
      if connection.processIdentifier <= 0 {
        // XPC calls the handler on its own queue when the process dies during the probe, so it must not be main-actor isolated.
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in } as? AppletRunnerProtocol
        proxy?.send(try RunnerCall.probe.message()) { _, _ in }
      }

      let deadline = ContinuousClock.now + .seconds(2)

      while connection.processIdentifier <= 0, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }

      try Task.checkCancellation()

      // A runner macOS refuses to start, as for a damaged container, dies before it connects.
      guard let peer = RunnerProcessIdentity(pid: connection.processIdentifier) else {
        throw RunnerLaunchFailure(reason: "The applet's runner process could not be identified.")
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
      return
    }

    throw RunnerLaunchFailure(reason: "ExtensionKit did not start a fresh applet runner.")
  }

  /// Runs before each start. A home the check cannot read or repair is logged and the start goes ahead; if macOS then refuses the
  /// runner, the pool leaves this slot out.
  private func repairContainer() {
    do {
      let removed = try RunnerContainer.repair(RunnerContainer.home(of: bundleIdentifier))
      guard !removed.isEmpty else { return }

      log.notice("Removed links from runner \(self.slot)'s container: \(removed.joined(separator: ", "), privacy: .public)")
    } catch {
      log.error("Could not check runner \(self.slot)'s container: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func findIdentity() async throws -> AppExtensionIdentity {
    if let identity { return identity }

    let point = try AppExtensionPoint(identifier: "net.johnsolo.Theseus.extension")
    let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: point)
    guard let found = monitor.identities.first(where: { $0.bundleIdentifier == bundleIdentifier }) else {
      throw ToolFailure("ExtensionKit does not list Theseus's applet runner, \(bundleIdentifier).")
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

/// The slot's runner process did not come up, which is the slot's fault and not the applet's.
struct RunnerLaunchFailure: LocalizedError {
  let reason: String

  var errorDescription: String? { reason }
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
      guard ContinuousClock.now < deadline else { throw ToolFailure("The previous applet runner did not exit.") }

      try await Task.sleep(for: .milliseconds(20))
    }
  }
}
