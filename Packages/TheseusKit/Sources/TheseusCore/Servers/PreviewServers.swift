import Foundation
import Observation
import Subprocess

/// Runs a project's dev servers and VS Code tasks. Each command has its own process group and log.
@MainActor
@Observable
public final class PreviewServers {
  public struct Configuration: Decodable, Equatable {
    public var name: String
    public var runtimeExecutable: String?
    public var runtimeArgs: [String]?
    /// A script run with node, in place of `runtimeExecutable`.
    public var program: String?
    public var args: [String]?
    public var port: Int?
    /// Where the server answers, when that is not `http://localhost:<port>`. A configuration with only this attaches to a server someone else runs.
    public var url: String?
    /// Relative to the project; `${workspaceFolder}` is the project.
    public var cwd: String?
    public var env: [String: String]?
    /// When `port` is taken: false fails, anything else takes a free port and follows the address the server prints. `PORT` tells the
    /// server the port it gets either way.
    public var autoPort: Bool?

    public var command: [String]? {
      if let runtimeExecutable { return [runtimeExecutable] + (runtimeArgs ?? []) }

      return program.map { ["node", $0] + (args ?? []) }
    }

    /// The page it serves, `http://localhost:3000` when it names neither.
    public var address: String { url ?? "http://localhost:\(port ?? 3000)" }

    public func directory(in project: URL) -> URL { PreviewServers.commandDirectory(cwd, in: project) }
  }

  nonisolated static func commandDirectory(_ cwd: String?, in project: URL) -> URL {
    let path = cwd?.replacing("${workspaceFolder}", with: project.path)
    let directory = path.map { $0.hasPrefix("/") ? URL(filePath: $0) : project.appending(path: $0) } ?? project
    return directory.resolvingSymlinksInPath().standardizedFileURL
  }

  public enum JobID: Hashable, Sendable {
    case server(String)
    case task(String)

    public var name: String {
      switch self {
      case .server(let name), .task(let name): name
      }
    }

    public var isTask: Bool {
      if case .task = self { return true }

      return false
    }
  }

  public typealias Approval = @MainActor (String, [String], URL, [String: String]) async throws -> Void

  private struct StartKey: Hashable {
    let project: URL
    let job: JobID
  }

  private enum Launch {
    case server(Configuration, URL)
    case task(VSCodeTask)
  }

  private struct LaunchFile: Decodable {
    var configurations: [Configuration]
  }

  /// The process groups one run of Theseus started, in `records/<its pid>.json`.
  private struct GroupRecord: Codable {
    var owner: ProcessMark
    var groups: [ProcessMark]
  }

  /// What a project's launch.json offers: its configurations, or why it cannot be read.
  public struct Offer: Equatable {
    public var configurations: [Configuration] = []
    public var tasks: [VSCodeTask] = []
    public var problem: String?

    public init(configurations: [Configuration] = [], tasks: [VSCodeTask] = [], problem: String? = nil) {
      self.configurations = configurations
      self.tasks = tasks
      self.problem = problem
    }
  }

  @MainActor
  @Observable
  public final class Run {
    public let id: String
    public let job: JobID
    public let project: URL
    /// The preview address, which can move to a free port.
    public fileprivate(set) var url: URL?
    public let log: URL
    fileprivate let runsCommand: Bool
    public let started = Date.now
    /// The command as its log's first line shows it; nil for a server Theseus only attached to.
    public fileprivate(set) var commandLine: String?
    public fileprivate(set) var processId: pid_t?
    /// Whether the server answered or the task started.
    public fileprivate(set) var isReady = false
    /// How the process ended; nil while it runs, and for a server Theseus only attached to.
    public fileprivate(set) var ending: String?
    public fileprivate(set) var ended: Date?
    /// Nil while it runs, and when no process of its own ran or started.
    public fileprivate(set) var exitCode: Int32?
    public fileprivate(set) var isStopping = false
    /// Why its start failed; nil when it answered, or was stopped before it did.
    public fileprivate(set) var startFailure: String?
    /// The user has seen how it ended.
    public fileprivate(set) var isDismissed = false

    public var name: String { job.name }
    public var isRunning: Bool { ending == nil }
    public var succeeded: Bool { job.isTask && !isRunning && startFailure == nil && exitCode == 0 }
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

    public func dismiss() { isDismissed = true }
  }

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
  @ObservationIgnored private let logs = FileManager.default.temporaryDirectory.appending(path: "Theseus-previews")
  /// Where each run of Theseus records the process groups it started.
  @ObservationIgnored private let records: URL
  @ObservationIgnored private var groups: [ProcessMark] = []
  /// Stopping what an earlier run left; starts wait for it, since a leftover may hold the port.
  @ObservationIgnored private var leftovers: Task<Void, Never>?

  public init(records: URL) { self.records = records }

  public static func file(in project: URL) -> URL { project.appending(path: ".claude/launch.json") }

  public static func tasksFile(in project: URL) -> URL { project.appending(path: ".vscode/tasks.json") }

  public static func configurations(in project: URL) throws -> [Configuration] {
    let file = file(in: project)
    let data: Data

    do {
      data = try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile {
      throw ToolFailure("\(file.path) does not exist. Write it as {\"version\": \"0.0.1\", \"configurations\": [{\"name\": \"dev\", \"runtimeExecutable\": \"npm\", \"runtimeArgs\": [\"run\", \"dev\"], \"port\": 5173}]}, then call preview_start with the name.")
    } catch {
      throw ToolFailure("\(file.path) could not be read: \(error.localizedDescription)")
    }

    do {
      let decoder = JSONDecoder()
      // The desktop app takes comments in the file.
      decoder.allowsJSON5 = true
      return try decoder.decode(LaunchFile.self, from: data).configurations
    } catch {
      throw ToolFailure("\(file.path) could not be read: \(error.localizedDescription)")
    }
  }

  /// Keeps `offers` current for the project, picking up edits by hand, by pulls and by the agent, until each `watch` has its `unwatch`.
  public func watch(_ project: URL) {
    let key = project.standardizedFileURL

    if watchers[key] != nil {
      watchers[key]?.consumers += 1
      return
    }

    offers[key] = Self.offer(in: key)
    let tasks = [Self.file(in: key), Self.tasksFile(in: key)].map { file in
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

  /// A project with neither file offers nothing, and that is no problem.
  private static func offer(in project: URL) -> Offer {
    let has = { (file: URL) in FileManager.default.fileExists(atPath: file.path) }

    do {
      return Offer(configurations: has(file(in: project)) ? try configurations(in: project) : [], tasks: has(tasksFile(in: project)) ? try tasks(in: project) : [])
    } catch {
      return Offer(problem: error.localizedDescription)
    }
  }

  public func run(_ job: JobID, in project: URL) -> Run? {
    let key = project.standardizedFileURL
    return runs.last { $0.project == key && $0.job == job }
  }

  /// Starts the named configuration and returns once its URL answers.
  public func start(_ name: String, in folder: URL, approve: Approval? = nil) async throws -> Run {
    try await start(.server(name), in: folder, approve: approve)
  }

  /// Starts the named task and returns once it runs.
  public func runTask(_ name: String, in folder: URL) async throws -> Run {
    try await start(.task(name), in: folder, approve: nil)
  }

  private func start(_ job: JobID, in folder: URL, approve: Approval?) async throws -> Run {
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
      let configurations = try Self.configurations(in: project)
      guard let configuration = configurations.first(where: { $0.name == name }) else {
        throw ToolFailure("launch.json has no configuration named \(name). It has: \(configurations.map(\.name).joined(separator: ", ")).")
      }
      guard let url = URL(string: configuration.address) else {
        throw ToolFailure("Configuration \(name) has a url that is not an address: \(configuration.address).")
      }

      launch = .server(configuration, url)
    case .task(let name):
      let tasks = try Self.tasks(in: project)
      guard let task = tasks.first(where: { $0.name == name }) else {
        throw ToolFailure("tasks.json has no task named \(name). It has: \(tasks.map(\.name).joined(separator: ", ")).")
      }

      launch = .task(task)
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
    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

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
    let server = Run(id: "\(prefix)-\(started)", job: job, project: project, url: url, log: logs.appending(path: "\(getpid())-\(started).log"), runsCommand: runsCommand)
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
      case .task(let task):
        let directory = task.directory(in: project)
        let command = try prepareLog(for: server, command: task.command, in: directory)
        try await spawn(command, in: directory, environment: task.env ?? [:], for: server)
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

      if let ending = server.ending { throw ToolFailure("\(server.name) \(ending) before \(address.absoluteString) answered.\n\(await logText(server, lines: 30, onlyErrors: false, search: nil))") }
      if server.isStopping { throw ToolFailure("\(server.name) was stopped before \(address.absoluteString) answered.") }
      if answered { return }

      if followsOutput, let printed = await printedAddress(server, at: address), printed.port != address.port {
        address = printed
        server.url = printed
        continue
      }

      guard ContinuousClock.now < deadline else {
        let failure = ToolFailure("\(server.name) did not answer at \(address.absoluteString) within 60 s, so it was stopped.\n\(await logText(server, lines: 30, onlyErrors: false, search: nil))")
        fail(server, failure)
        stop(server)
        throw failure
      }

      try await Task.sleep(for: .milliseconds(250))
    }
  }

  /// The first local address the server printed to its log, on the port it printed and the configured path.
  private func printedAddress(_ server: Run, at url: URL) async -> URL? {
    let logFile = server.log
    let text = await Task.detached {
      do {
        return try String(contentsOf: logFile, encoding: .utf8)
      } catch CocoaError.fileReadNoSuchFile {
        return ""
      } catch {
        log.error("Server log not read \(logFile.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return ""
      }
    }.value
    // Past the header Theseus writes, whose command line could hold an address of its own.
    let output = text.range(of: "\n\n").map { text[$0.upperBound...] } ?? ""
    let plain = output.replacing(/\u{1B}\[[0-9;]*m/, with: "")
    guard let match = plain.firstMatch(of: /https?:\/\/(?:localhost|127\.0\.0\.1|\[::1\]):(\d+)/), let port = Int(match.1) else { return nil }

    var address = URLComponents(url: url, resolvingAgainstBaseURL: false)
    address?.port = port
    return address?.url
  }

  /// Marks a start as failed and adds why to the end of its log, which is all the log holds when nothing ran.
  private func fail(_ server: Run, _ error: Error) {
    guard server.startFailure == nil else { return }

    let reason = error.localizedDescription.split(separator: "\n").first.map(String.init) ?? error.localizedDescription

    server.startFailure = reason

    if !FileManager.default.fileExists(atPath: server.log.path) { FileManager.default.createFile(atPath: server.log.path, contents: nil) }

    do {
      let file = try FileHandle(forWritingTo: server.log)
      _ = try file.seekToEnd()
      try file.write(contentsOf: Data("\n# \(reason)\n".utf8))
      try file.close()
    } catch {
      log.error("Start failure not written to \(server.log.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    if server.processId == nil { end(server, "could not start") }
  }

  private func prepareLog(for server: Run, command: [String], in directory: URL) throws -> [String] {
    let command = command.map { $0.replacing("${workspaceFolder}", with: server.project.path) }
    let commandLine = "$ \(command.joined(separator: " "))"
    server.commandLine = commandLine
    let header = "\(commandLine)\n# \(server.name), started \(server.started.formatted(date: .numeric, time: .standard))\n# in \(directory.path)\n\n"

    try Data(header.utf8).write(to: server.log)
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

    if let group = ProcessMark(processId) {
      groups.append(group)
      saveGroups()
    }

    if server.isStopping || Task.isCancelled {
      server.isStopping = true
      Task { await stopProcessGroups([processId], grace: .seconds(3)) }
    }
  }

  private func end(_ server: Run, _ ending: String, exitCode: Int32? = nil) {
    guard server.ending == nil else { return }

    server.ending = ending
    server.exitCode = exitCode
    server.ended = .now
    server.processId = nil
    saveGroups()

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

    await stopProcessGroups(groups.filter(\.groupIsAlive).map(\.id), grace: grace)
    groups = []
    saveGroups()
  }

  /// Stops the process groups that earlier runs of Theseus recorded and that still run, leaving those of a Theseus still running,
  /// and deletes the logs of runs that are gone.
  public func stopLeftovers() {
    let records = records
    let logs = logs

    leftovers = Task {
      let files: [URL]

      do {
        files = try FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)
      } catch CocoaError.fileReadNoSuchFile {
        files = []
      } catch {
        log.error("Could not list \(records.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        files = []
      }

      var stale: [pid_t] = []

      for file in files where file.pathExtension == "json" {
        do {
          let record = try JSONDecoder().decode(GroupRecord.self, from: Data(contentsOf: file))
          if record.owner.isAlive { continue }

          stale += record.groups.filter(\.groupIsAlive).map(\.id)
        } catch {
          log.error("Unreadable server record \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        do {
          try FileManager.default.removeItem(at: file)
        } catch {
          log.error("Server record not removed \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
      }

      let logFiles: [URL]

      do {
        logFiles = try FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)
      } catch CocoaError.fileReadNoSuchFile {
        logFiles = []
      } catch {
        log.error("Could not list \(logs.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        logFiles = []
      }

      // A log is named for the pid of the Theseus that wrote it.
      for file in logFiles {
        guard let pid = file.lastPathComponent.split(separator: "-").first.flatMap({ pid_t($0) }), kill(pid, 0) != 0, errno == ESRCH else { continue }

        do {
          try FileManager.default.removeItem(at: file)
        } catch {
          log.error("Server log not removed \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
      }

      await stopProcessGroups(stale, grace: .seconds(2))
    }
  }

  /// Writes the groups that still run to this run's record, or removes the record when none do.
  private func saveGroups() {
    groups = groups.filter(\.groupIsAlive)

    let file = records.appending(path: "\(getpid()).json")

    guard let owner = ProcessMark(getpid()), !groups.isEmpty else {
      do {
        try FileManager.default.removeItem(at: file)
      } catch CocoaError.fileNoSuchFile {
        return
      } catch {
        log.error("Server record not removed \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }

      return
    }

    do {
      try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
      try JSONEncoder().encode(GroupRecord(owner: owner, groups: groups)).write(to: file, options: .atomic)
    } catch {
      log.error("Could not record server groups: \(error.localizedDescription, privacy: .public)")
    }
  }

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

  public func server(_ id: String, in project: URL) throws -> Run {
    let key = project.standardizedFileURL
    guard let server = runs.first(where: { $0.project == key && !$0.job.isTask && $0.id == id }) else {
      throw ToolFailure("No server in this project has id \(id); preview_list shows them.")
    }

    return server
  }

  /// The end of the server's output, optionally only the lines that look like errors or that contain `search`.
  public func logText(_ server: Run, lines: Int, onlyErrors: Bool, search: String?) async -> String {
    await Self.readLog(server.log, lines: lines, onlyErrors: onlyErrors, search: search)
  }

  @concurrent
  public static func readLog(_ file: URL, lines: Int, onlyErrors: Bool, search: String?) async -> String {
    let handle: FileHandle

    do {
      handle = try FileHandle(forReadingFrom: file)
    } catch CocoaError.fileNoSuchFile {
      return "(no output yet)"
    } catch {
      log.error("Server log not opened \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return "(no output yet)"
    }

    defer { do { try handle.close() } catch { log.error("Server log not closed \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)") } }

    let limit = 512 * 1024
    let data: Data

    do {
      let end = try handle.seekToEnd()
      let start = end > limit ? end - UInt64(limit) : 0
      try handle.seek(toOffset: start)
      data = try handle.read(upToCount: Int(end - start)) ?? Data()
    } catch {
      return "(no output yet)"
    }

    let errorWords = ["error", "exception", "failed", "fatal"]
    let kept = String(decoding: data, as: UTF8.self).replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "").trimmingCharacters(in: .newlines).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init).filter { line in
      (!onlyErrors || errorWords.contains { line.localizedCaseInsensitiveContains($0) }) && (search.map { line.localizedCaseInsensitiveContains($0) } ?? true)
    }

    return kept.isEmpty ? "(no matching output)" : kept.suffix(lines).joined(separator: "\n").trimmingCharacters(in: .newlines)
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
