import Foundation
import Observation
import Subprocess

/// Runs a project's dev servers and VS Code tasks. Each command has its own process group and log.
@MainActor
@Observable
public final class PreviewServers {
  /// A job by its kind and name: a launch.json configuration or a tasks.json task.
  public enum JobID: Hashable, Sendable {
    /// A launch.json configuration by name.
    case server(String)
    /// A tasks.json task by name.
    case task(String)

    /// The configuration's or task's name.
    public var name: String {
      switch self {
      case .server(let name), .task(let name): name
      }
    }

    /// Whether the job is a tasks.json task.
    public var isTask: Bool {
      if case .task = self { return true }

      return false
    }
  }

  /// Asks the user before a server's command runs, given its name, command line, folder and added environment; throws to refuse.
  public typealias Approval = @MainActor (String, [String], URL, [String: String]) async throws -> Void

  private struct StartKey: Hashable {
    let project: URL
    let job: JobID
  }

  private enum Launch {
    case server(LaunchFiles.Configuration, URL)
    /// A task with its values filled in, and as its log shows it.
    case task(VSCodeTask, logged: VSCodeTask)
  }

  /// What a project's launch.json offers: its configurations, or why it cannot be read.
  public struct Offer: Equatable {
    /// The launch.json configurations.
    public var configurations: [LaunchFiles.Configuration] = []
    /// The tasks.json tasks that run a command.
    public var tasks: [VSCodeTask] = []
    /// Why a file could not be read, nil when both read or are missing.
    public var problem: String?

    /// Makes an offer from what the files hold.
    public init(configurations: [LaunchFiles.Configuration] = [], tasks: [VSCodeTask] = [], problem: String? = nil) {
      self.configurations = configurations
      self.tasks = tasks
      self.problem = problem
    }
  }

  /// One start of a server or task: its process, address, log and how it ended.
  @MainActor
  @Observable
  public final class Run {
    /// The run's id, such as `server-3`, which `preview_*` tools take.
    public let id: String
    /// The configuration or task this run started.
    public let job: JobID
    /// The project folder, standardized.
    public let project: URL
    /// The preview address, which can move to a free port.
    public fileprivate(set) var url: URL?
    /// The run's log file.
    public let log: URL
    fileprivate let runsCommand: Bool
    /// When the run began.
    public let started = Date.now
    /// The command as its log's first line shows it; nil for a server Theseus only attached to.
    public fileprivate(set) var commandLine: String?
    /// The id of the process that leads the run's process group; nil before it starts and once it ends.
    public fileprivate(set) var processId: pid_t?
    /// Whether the server answered or the task started.
    public fileprivate(set) var isReady = false
    /// How the process ended; nil while it runs, and for a server Theseus only attached to.
    public fileprivate(set) var ending: String?
    /// When the run ended; nil while it runs.
    public fileprivate(set) var ended: Date?
    /// Nil while it runs, and when no process of its own ran or started.
    public fileprivate(set) var exitCode: Int32?
    /// Whether someone asked the run to stop.
    public fileprivate(set) var isStopping = false
    /// Why its start failed; nil when it answered, or was stopped before it did.
    public fileprivate(set) var startFailure: String?
    /// The user has seen how it ended.
    public fileprivate(set) var isDismissed = false
    /// The output's last line, read once a second while it runs; nil before it prints anything.
    public fileprivate(set) var lastLine: String?

    /// The configuration's or task's name.
    public var name: String { job.name }
    /// Whether the run has not ended.
    public var isRunning: Bool { ending == nil }
    /// Whether a task ran to an exit code of 0; always false for a server.
    public var succeeded: Bool { job.isTask && !isRunning && startFailure == nil && exitCode == 0 }
    /// Whether the run ended in a failed start, or ended without being asked to and without succeeding.
    public var failed: Bool { !isRunning && (startFailure != nil || !isStopping && !succeeded) }
    /// A failure the user has not seen yet.
    public var needsAttention: Bool { failed && !isDismissed }

    fileprivate init(id: String, job: JobID, project: URL, url: URL?, log: URL, runsCommand: Bool) {
      self.id = id
      self.job = job
      self.project = project
      self.url = url
      self.log = log
      self.runsCommand = runsCommand
    }

    /// Marks how the run ended as seen.
    public func dismiss() { isDismissed = true }
  }

  /// Every run started since launch, oldest first, ended ones included.
  public private(set) var runs: [Run] = []
  /// The launch.json and tasks.json of each project a window shows, read again whenever either changes.
  public private(set) var offers: [URL: Offer] = [:]
  /// Runs when a server stops without being asked to.
  @ObservationIgnored public var onFailure: ((Run) -> Void)?
  @ObservationIgnored private var started = 0
  @ObservationIgnored private var starting: [StartKey: Task<Run, any Error>] = [:]
  /// Callers waiting on another caller's startup, which keeps that startup going when its first caller is cancelled.
  @ObservationIgnored private var joiners: [StartKey: Int] = [:]
  /// Each watched project's file watches and how many windows show it.
  @ObservationIgnored private var watchers: [URL: (consumers: Int, tasks: [Task<Void, Never>])] = [:]
  @ObservationIgnored private let ledger: ProcessLedger
  /// Stopping what an earlier run left; starts wait for it, since a leftover may hold the port.
  @ObservationIgnored private var leftovers: Task<Void, Never>?

  /// `records` is where each run of Theseus records the process groups it started.
  public init(records: URL) { ledger = ProcessLedger(records: records) }

  /// Keeps `offers` current for the project, picking up edits by hand, by pulls and by the agent, until each `watch` has its `unwatch`.
  public func watch(_ project: URL) {
    let key = project.standardizedFileURL

    if watchers[key] != nil {
      watchers[key]?.consumers += 1
      return
    }

    offers[key] = Self.offer(in: key)
    let files = LaunchFiles(key)
    let tasks = [files.launchFile, files.tasksFile].map { file in
      Task { [weak self] in
        for await _ in treeChanges(in: file.deletingLastPathComponent(), matching: file) {
          guard let self else { return }

          let offer = Self.offer(in: key)
          if offers[key] != offer { offers[key] = offer }
        }
      }
    }
    watchers[key] = (1, tasks)
  }

  /// One consumer of the project left; the last one ends its file watches and drops its offer.
  public func unwatch(_ project: URL) {
    let key = project.standardizedFileURL
    guard let watcher = watchers[key] else { return }

    if watcher.consumers > 1 {
      watchers[key]?.consumers -= 1
      return
    }

    for task in watcher.tasks { task.cancel() }

    watchers[key] = nil
    offers[key] = nil
  }

  /// What the project's launch.json and tasks.json hold now. A project with neither file offers nothing, and that is no problem.
  public static func offer(in project: URL) -> Offer {
    let files = LaunchFiles(project)
    let has = { (file: URL) in FileManager.default.fileExists(atPath: file.path) }

    do {
      return Offer(configurations: has(files.launchFile) ? try files.configurations() : [], tasks: has(files.tasksFile) ? try files.tasks() : [])
    } catch {
      return Offer(problem: error.localizedDescription)
    }
  }

  /// The latest run of `job` in `project`, running or not.
  public func run(_ job: JobID, in project: URL) -> Run? {
    let key = project.standardizedFileURL
    return runs.last { $0.project == key && $0.job == job }
  }

  /// Starts the named configuration and returns once its URL answers.
  public func start(_ name: String, in folder: URL, approve: Approval? = nil) async throws -> Run {
    try await start(.server(name), in: folder, approve: approve)
  }

  /// Starts the named task with a value for each of its variables, by key, and returns once it runs.
  public func runTask(_ name: String, in folder: URL, values: [String: String] = [:]) async throws -> Run {
    try await start(.task(name), in: folder, values: values, approve: nil)
  }

  private func start(_ job: JobID, in folder: URL, values: [String: String] = [:], approve: Approval?) async throws -> Run {
    let project = folder.standardizedFileURL
    let key = StartKey(project: project, job: job)

    if let startup = starting[key] {
      joiners[key, default: 0] += 1
      defer { joiners[key, default: 1] -= 1 }

      let run = try await startup.value
      try Task.checkCancellation()
      return run
    }

    if let running = run(job, in: project), running.isRunning {
      guard !running.isStopping else { throw ToolFailure("\(job.name) is stopping.") }

      return running
    }

    let launch: Launch

    switch job {
    case .server(let name):
      let configurations = try LaunchFiles(project).configurations()
      guard let configuration = configurations.first(where: { $0.name == name }) else {
        throw ToolFailure("launch.json has no configuration named \(name). It has: \(configurations.map(\.name).joined(separator: ", ")).")
      }
      guard let url = URL(string: configuration.address) else {
        throw ToolFailure("Configuration \(name) has a url that is not an address: \(configuration.address).")
      }

      launch = .server(configuration, url)
    case .task(let name):
      let tasks = try LaunchFiles(project).tasks()
      guard let task = tasks.first(where: { $0.name == name }) else {
        throw ToolFailure("tasks.json has no task named \(name). It has: \(tasks.map(\.name).joined(separator: ", ")).")
      }

      launch = .task(try task.filled(with: values, in: project), logged: try task.masked(with: values, in: project))
    }

    let startup = Task { try await start(launch, job: job, in: project, approve: approve) }
    starting[key] = startup
    defer { starting[key] = nil }

    return try await withTaskCancellationHandler {
      try await startup.value
    } onCancel: {
      Task { @MainActor in
        if joiners[key, default: 0] == 0 { startup.cancel() }
      }
    }
  }

  /// Once the job is found, a start that fails leaves a run whose log says why.
  private func start(_ launch: Launch, job: JobID, in project: URL, approve: Approval?) async throws -> Run {
    await leftovers?.value
    try Task.checkCancellation()

    started += 1
    let serverLog = try ServerLog(number: started)

    let url: URL?
    let runsCommand: Bool

    switch launch {
    case .server(let configuration, let address):
      url = address
      runsCommand = configuration.command != nil
    case .task:
      url = nil
      runsCommand = true
    }

    let prefix = job.isTask ? "task" : "server"
    let server = Run(id: "\(prefix)-\(started)", job: job, project: project, url: url, log: serverLog.file, runsCommand: runsCommand)
    runs.append(server)

    do {
      switch launch {
      case .server(let configuration, let configuredAddress):
        var address = configuredAddress
        var followsOutput = false

        if let command = configuration.command {
          var environment = configuration.env ?? [:]
          environment["PORT"] = environment["PORT"] ?? configuration.port.map(String.init)
          let directory = configuration.directory(in: project)
          let command = try prepareLog(for: server, command: command, in: directory)

          if await Self.answers(address) {
            var moved = URLComponents(url: address, resolvingAgainstBaseURL: false)
            moved?.port = Self.freePort()

            guard configuration.autoPort != false, let free = moved?.port, let url = moved?.url else {
              throw ToolFailure("\(address.absoluteString) already answers, so another process holds the port. Stop it, or open that address with navigate.")
            }

            address = url
            server.url = url
            followsOutput = true
            environment["PORT"] = String(free)
          }

          try Task.checkCancellation()
          try await approve?(server.name, command, directory, environment)
          try await spawn(command, in: directory, environment: environment, for: server)
        }

        try await waitForAnswer(server, at: address, followsOutput: followsOutput)
      case .task(let task, let logged):
        let directory = task.directory(in: project)
        _ = try prepareLog(for: server, command: logged.command, in: logged.directory(in: project))
        try await spawn(task.command, in: directory, environment: task.env ?? [:], for: server)
      }
    } catch is CancellationError {
      stop(server)

      if server.processId == nil { end(server, "stopped") }

      throw CancellationError()
    } catch {
      if !server.isStopping {
        fail(server, error)
      } else if server.processId == nil {
        end(server, "stopped")
      }

      throw error
    }

    server.isReady = true
    return server
  }

  private func waitForAnswer(_ server: Run, at initialAddress: URL, followsOutput: Bool) async throws {
    var address = initialAddress
    let deadline = ContinuousClock.now + .seconds(60)

    while true {
      let answered = await Self.answers(address)
      try Task.checkCancellation()

      if let ending = server.ending { throw ToolFailure("\(server.name) \(ending) before \(address.absoluteString) answered.\n\(await ServerLog(server.log).tail(lines: 30, onlyErrors: false, search: nil))") }
      if server.isStopping { throw ToolFailure("\(server.name) was stopped before \(address.absoluteString) answered.") }
      if answered { return }

      if followsOutput, let printed = await ServerLog(server.log).printedAddress(at: address), printed.port != address.port {
        address = printed
        server.url = printed
        continue
      }

      guard ContinuousClock.now < deadline else {
        let failure = ToolFailure("\(server.name) did not answer at \(address.absoluteString) within 60 s, so it was stopped.\n\(await ServerLog(server.log).tail(lines: 30, onlyErrors: false, search: nil))")
        fail(server, failure)
        stop(server)
        throw failure
      }

      try await Task.sleep(for: .milliseconds(250))
    }
  }

  /// Marks a start as failed and adds why to the end of its log, which is all the log holds when nothing ran.
  private func fail(_ server: Run, _ error: Error) {
    guard server.startFailure == nil else { return }

    let reason = error.localizedDescription.split(separator: "\n").first.map(String.init) ?? error.localizedDescription

    server.startFailure = reason
    ServerLog(server.log).append(failure: reason)

    if server.processId == nil { end(server, "could not start") }
  }

  private func prepareLog(for server: Run, command: [String], in directory: URL) throws -> [String] {
    let command = command.map { $0.replacing("${workspaceFolder}", with: server.project.path) }
    let commandLine = "$ \(command.joined(separator: " "))"
    server.commandLine = commandLine

    try ServerLog(server.log).begin(commandLine, name: server.name, started: server.started, in: directory)
    return command
  }

  private func spawn(_ command: [String], in directory: URL, environment: [String: String], for server: Run) async throws {
    try Task.checkCancellation()

    // Wait for the PID even if the request is cancelled during process creation.
    let launch = Task {
      try await startLogged("exec \"$0\" \"$@\"", arguments: command, in: directory, log: server.log, environment: Dictionary(uniqueKeysWithValues: environment.map { (Environment.Key(stringLiteral: $0.key), $0.value) })) { [weak self] outcome in
        switch outcome {
        case .success(let code): self?.end(server, server.isStopping ? "stopped" : "exited (\(code))", exitCode: code)
        case .failure(let error): self?.end(server, server.isStopping ? "stopped" : "could not start: \(error.localizedDescription)")
        }
      }
    }
    let processId = try await launch.value
    guard server.isRunning else { return }

    server.processId = processId
    ledger.add(processId)
    followOutput(of: server)

    if server.isStopping || Task.isCancelled {
      server.isStopping = true
      Task { await stopProcessGroups([processId], grace: .seconds(3)) }
    }
  }

  /// Keeps `lastLine` current once a second while the run lasts, then reads it once more after it ends.
  private func followOutput(of server: Run) {
    Task {
      while true {
        let line = await ServerLog(server.log).lastLine()

        if server.lastLine != line { server.lastLine = line }

        guard server.isRunning else { return }

        do {
          try await Task.sleep(for: .seconds(1))
        } catch {
          return
        }
      }
    }
  }

  private func end(_ server: Run, _ ending: String, exitCode: Int32? = nil) {
    guard server.ending == nil else { return }

    server.ending = ending
    server.exitCode = exitCode
    server.ended = .now
    server.processId = nil
    ledger.save()

    if server.failed { onFailure?(server) }
  }

  /// Signals the server's whole process group.
  public func stop(_ server: Run) {
    guard server.isRunning, !server.isStopping else { return }

    server.isStopping = true
    if let processId = server.processId {
      Task { await stopProcessGroups([processId], grace: .seconds(3)) }
    } else if !server.runsCommand {
      end(server, "detached")
    }
  }

  /// For quitting: stops every process group this run started, killing what has not exited after `grace`.
  public func stopForQuit(grace: Duration) async {
    for server in runs where server.isRunning { server.isStopping = true }

    await ledger.stopEveryGroup(grace: grace)
  }

  /// Stops the process groups that earlier runs of Theseus recorded and that still run, leaving those of a Theseus still running,
  /// and deletes the logs of runs that are gone.
  public func stopLeftovers() {
    leftovers = Task { [ledger] in
      let stale = ledger.takeLeftovers()
      ServerLog.removeLeftovers()
      await stopProcessGroups(stale, grace: .seconds(2))
    }
  }

  /// Stops every run in `project`.
  public func stopAll(in project: URL) {
    for server in runs where server.project == project.standardizedFileURL { stop(server) }
  }

  /// Returns once the server has ended, or when `limit` passes.
  /// Waits for the process to go and for its startup to give up, so a start that follows begins a new one.
  public func wait(for server: Run, limit: Duration) async {
    let deadline = ContinuousClock.now + limit

    while server.isRunning, ContinuousClock.now < deadline {
      do {
        try await Task.sleep(for: .milliseconds(200))
      } catch {
        return
      }
    }

    _ = await starting[StartKey(project: server.project, job: server.job)]?.result
  }

  /// The server run with `id` in `project`; throws a failure that points to `preview_list` when there is none.
  public func server(_ id: String, in project: URL) throws -> Run {
    let key = project.standardizedFileURL
    guard let server = runs.first(where: { $0.project == key && !$0.job.isTask && $0.id == id }) else {
      throw ToolFailure("No server in this project has id \(id); preview_list shows them.")
    }

    return server
  }

  /// Whether something answers HTTP there. A refused connection is the one sure no; a slow first build times out and is asked again.
  private static func answers(_ url: URL) async -> Bool {
    do {
      _ = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2))
      return true
    } catch {
      // Only errors that need a reply from the server mean something listens there.
      let replied = [NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid,
                     NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired, NSURLErrorBadServerResponse,
                     NSURLErrorZeroByteResource, NSURLErrorHTTPTooManyRedirects, NSURLErrorRedirectToNonExistentLocation, NSURLErrorUserAuthenticationRequired]
      return replied.contains((error as NSError).code)
    }
  }

  /// A port nothing listens on, found by letting the system pick one.
  public nonisolated static func freePort() -> Int? {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }

    var address = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)

    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian

    let isBound = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0 }
    }

    return isBound ? Int(UInt16(bigEndian: address.sin_port)) : nil
  }
}
