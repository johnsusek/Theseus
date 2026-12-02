import Foundation
import Observation
import Subprocess

/// Dev servers started from a project's `.claude/launch.json`, the file the Claude desktop app reads too, from the Servers menu or by
/// the agent's preview tools. They are children of Theseus, each in a session of its own so the whole tree can be signaled, and they
/// stop when Theseus quits.
@MainActor
@Observable
final class PreviewServers {
  struct Configuration: Decodable, Equatable {
    var name: String
    var runtimeExecutable: String?
    var runtimeArgs: [String]?
    /// A script run with node, in place of `runtimeExecutable`.
    var program: String?
    var args: [String]?
    var port: Int?
    /// Where the server answers, when that is not `http://localhost:<port>`. A configuration with only this attaches to a server someone else runs.
    var url: String?
    /// Relative to the project; `${workspaceFolder}` is the project.
    var cwd: String?
    var env: [String: String]?
    /// When `port` is taken: false fails, anything else takes a free port and tells the server through `PORT`.
    var autoPort: Bool?

    var command: [String]? {
      if let runtimeExecutable { return [runtimeExecutable] + (runtimeArgs ?? []) }

      return program.map { ["node", $0] + (args ?? []) }
    }

    /// The page it serves, `http://localhost:3000` when it names neither.
    var address: String { url ?? "http://localhost:\(port ?? 3000)" }

    func directory(in project: URL) -> URL {
      let path = cwd?.replacing("${workspaceFolder}", with: project.path)
      let directory = path.map { $0.hasPrefix("/") ? URL(filePath: $0) : project.appending(path: $0) } ?? project
      return directory.resolvingSymlinksInPath().standardizedFileURL
    }
  }

  typealias Approval = @MainActor (String, [String], URL, [String: String]) async throws -> Void

  private struct StartKey: Hashable {
    let project: URL
    let name: String
  }

  private struct LaunchFile: Decodable {
    var configurations: [Configuration]
  }

  /// What a project's launch.json offers: its configurations, or why it cannot be read.
  struct Offer: Equatable {
    var configurations: [Configuration] = []
    var problem: String?
  }

  @MainActor
  @Observable
  final class Server {
    let id: String
    let name: String
    let project: URL
    let url: URL
    let log: URL
    fileprivate let runsCommand: Bool
    let started = Date.now
    fileprivate(set) var processId: pid_t?
    /// Whether its URL answered.
    fileprivate(set) var isReady = false
    /// How the process ended; nil while it runs, and for a server Theseus only attached to.
    fileprivate(set) var ending: String?
    fileprivate(set) var ended: Date?
    /// Nil while it runs, and when no process of its own ran or started.
    fileprivate(set) var exitCode: Int32?
    fileprivate(set) var isStopping = false
    /// The user has seen how it ended.
    fileprivate(set) var isDismissed = false

    var isRunning: Bool { ending == nil }
    var failed: Bool { ending != nil && !isStopping }
    /// A failure the user has not seen yet.
    var needsAttention: Bool { failed && !isDismissed }

    fileprivate init(id: String, name: String, project: URL, url: URL, log: URL, runsCommand: Bool) {
      self.id = id
      self.name = name
      self.project = project
      self.url = url
      self.log = log
      self.runsCommand = runsCommand
    }

    func dismiss() { isDismissed = true }
  }

  private(set) var servers: [Server] = []
  /// The launch.json of each project a window shows, read again every second.
  private(set) var offers: [URL: Offer] = [:]
  /// Runs when a server stops without being asked to.
  @ObservationIgnored var onFailure: ((Server) -> Void)?
  @ObservationIgnored private var started = 0
  @ObservationIgnored private var starting: [StartKey: Task<Server, any Error>] = [:]
  @ObservationIgnored private var watching: Task<Void, Never>?
  @ObservationIgnored private let logs = FileManager.default.temporaryDirectory.appending(path: "Theseus-previews")

  static func file(in project: URL) -> URL { project.appending(path: ".claude/launch.json") }

  static func configurations(in project: URL) throws -> [Configuration] {
    let file = file(in: project)
    guard let data = try? Data(contentsOf: file) else {
      throw ToolFailure("\(file.path) does not exist. Write it as {\"version\": \"0.0.1\", \"configurations\": [{\"name\": \"dev\", \"runtimeExecutable\": \"npm\", \"runtimeArgs\": [\"run\", \"dev\"], \"port\": 5173}]}, then call preview_start with the name.")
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

  /// Keeps `offers` current for the project, picking up edits by hand, by pulls and by the agent.
  func watch(_ project: URL) {
    let key = project.standardizedFileURL
    if offers[key] == nil { offers[key] = Self.offer(in: key) }

    watching = watching ?? Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        guard let self else { return }

        for project in self.offers.keys {
          let offer = Self.offer(in: project)
          if self.offers[project] != offer { self.offers[project] = offer }
        }
      }
    }
  }

  /// A project with no launch.json offers nothing, and that is no problem.
  private static func offer(in project: URL) -> Offer {
    guard FileManager.default.fileExists(atPath: file(in: project).path) else { return Offer() }

    do {
      return Offer(configurations: try configurations(in: project))
    } catch {
      return Offer(problem: error.localizedDescription)
    }
  }

  /// The project's latest server of that name.
  func server(named name: String, in project: URL) -> Server? {
    let key = project.standardizedFileURL
    return servers.last { $0.project == key && $0.name == name }
  }

  /// Starts the named configuration and returns once its URL answers. A server of that name already running for the project is returned as it is.
  func start(_ name: String, in folder: URL, approve: Approval? = nil) async throws -> Server {
    let project = folder.standardizedFileURL
    let key = StartKey(project: project, name: name)

    if let startup = starting[key] {
      let server = try await startup.value
      try Task.checkCancellation()
      return server
    }

    if let running = server(named: name, in: project), running.isRunning {
      guard !running.isStopping else { throw ToolFailure("\(name) is stopping.") }

      return running
    }

    let configurations = try Self.configurations(in: project)
    guard let configuration = configurations.first(where: { $0.name == name }) else {
      throw ToolFailure("launch.json has no configuration named \(name). It has: \(configurations.map(\.name).joined(separator: ", ")).")
    }

    let startup = Task { try await start(configuration, in: project, approve: approve) }
    starting[key] = startup
    defer { starting[key] = nil }

    return try await withTaskCancellationHandler {
      try await startup.value
    } onCancel: {
      startup.cancel()
    }
  }

  private func start(_ configuration: Configuration, in project: URL, approve: Approval?) async throws -> Server {
    let name = configuration.name
    let command = configuration.command
    let directory = configuration.directory(in: project)
    var address = configuration.address
    var environment = configuration.env ?? [:]

    if command != nil, let taken = URL(string: address), await Self.answers(taken) {
      guard configuration.autoPort != false, let free = Self.freePort() else {
        throw ToolFailure("\(taken.absoluteString) already answers, so another process holds the port. Stop it, or open that address with navigate.")
      }

      address = "http://localhost:\(free)"
      environment["PORT"] = String(free)
    }

    guard let url = URL(string: address) else { throw ToolFailure("Configuration \(name) has a url that is not an address: \(address).") }
    try Task.checkCancellation()

    if let command { try await approve?(name, command, directory, environment) }

    try Task.checkCancellation()

    started += 1
    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

    let server = Server(id: "server-\(started)", name: name, project: project, url: url, log: logs.appending(path: "\(ProcessInfo.processInfo.processIdentifier)-\(started).log"), runsCommand: command != nil)

    servers.append(server)

    if let command {
      do {
        try await launch(command, in: directory, environment: environment, for: server)
      } catch {
        end(server, server.isStopping ? "stopped" : "could not start: \(error.localizedDescription)")
        throw error
      }
    }

    let deadline = ContinuousClock.now + .seconds(60)

    do {
      while true {
        let answered = await Self.answers(url)
        try Task.checkCancellation()

        if let ending = server.ending { throw ToolFailure("\(name) \(ending) before \(address) answered.\n\(logText(server, lines: 30, onlyErrors: false, search: nil))") }
        if server.isStopping { throw ToolFailure("\(name) was stopped before \(address) answered.") }
        if answered { break }

        guard ContinuousClock.now < deadline else {
          stop(server)
          throw ToolFailure("\(name) did not answer at \(address) within 60 s, so it was stopped.\n\(logText(server, lines: 30, onlyErrors: false, search: nil))")
        }

        try await Task.sleep(for: .milliseconds(250))
      }
    } catch is CancellationError {
      stop(server)
      throw CancellationError()
    }

    server.isReady = true
    return server
  }

  /// Runs the command through a shell that sends both of its outputs to the server's log file.
  private func launch(_ command: [String], in directory: URL, environment: [String: String], for server: Server) async throws {
    let header = "# \(server.name), started \(server.started.formatted(date: .numeric, time: .standard))\n# in \(directory.path)\n$ \(command.joined(separator: " "))\n\n"
    try Data(header.utf8).write(to: server.log)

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

    if server.isStopping || Task.isCancelled {
      server.isStopping = true
      stopProcessGroup(processId)
    }
  }

  private func end(_ server: Server, _ ending: String, exitCode: Int32? = nil) {
    guard server.ending == nil else { return }

    server.ending = ending
    server.exitCode = exitCode
    server.ended = .now
    server.processId = nil

    if server.failed { onFailure?(server) }
  }

  /// Signals the server's whole process group.
  func stop(_ server: Server) {
    guard server.isRunning, !server.isStopping else { return }

    server.isStopping = true
    if let processId = server.processId {
      stopProcessGroup(processId)
    } else if !server.runsCommand {
      end(server, "detached")
    }
  }

  func stopAll(in project: URL? = nil) {
    for server in servers where project.map({ server.project == $0.standardizedFileURL }) ?? true { stop(server) }
  }

  /// Returns once the server has ended, or when `limit` passes.
  func wait(for server: Server, limit: Duration) async {
    let deadline = ContinuousClock.now + limit

    while server.isRunning, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(200)) }
  }

  func server(_ id: String, in project: URL) throws -> Server {
    let key = project.standardizedFileURL
    guard let server = servers.first(where: { $0.project == key && $0.id == id }) else {
      throw ToolFailure("No server in this project has id \(id); preview_list shows them.")
    }

    return server
  }

  /// The end of the server's output, optionally only the lines that look like errors or that contain `search`.
  func logText(_ server: Server, lines: Int, onlyErrors: Bool, search: String?) -> String {
    guard let data = try? Data(contentsOf: server.log) else { return "(no output yet)" }

    let errorWords = ["error", "exception", "failed", "fatal"]
    let kept = String(decoding: data.suffix(512 * 1024), as: UTF8.self).replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "").trimmingCharacters(in: .newlines).split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { line in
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
      return ![NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost].contains((error as NSError).code)
    }
  }

  /// A port nothing listens on, found by letting the system pick one.
  private static func freePort() -> Int? {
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
