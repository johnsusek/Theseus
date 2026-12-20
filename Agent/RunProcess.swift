import Foundation

struct ProcessResult: Sendable {
  var status: Int32
  var output: String
  var errors: String
  /// The deadline passed and the process's group was stopped.
  var timedOut: Bool
}

/// Collects what a pipe receives until `finish`, without waiting for every writer to close it, since a background child of the
/// process can hold it open long after the process ends.
private final class PipeReader: @unchecked Sendable {
  let pipe = Pipe()
  private let queue = DispatchQueue(label: "net.johnsolo.TheseusAgent.pipe")
  private let descriptor: Int32
  private let source: DispatchSourceRead
  private var data = Data()

  init() {
    descriptor = pipe.fileHandleForReading.fileDescriptor
    _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
    source.setEventHandler { [unowned self] in drain() }
    source.resume()
  }

  deinit { source.cancel() }

  /// Reads what is waiting, on the queue. A read source fires again and again at end of file, so that ends it.
  private func drain() {
    var buffer = [UInt8](repeating: 0, count: 65536)

    while true {
      let count = read(descriptor, &buffer, buffer.count)

      if count == 0 { source.cancel() }

      guard count > 0 else { return }

      data.append(contentsOf: buffer[..<count])
    }
  }

  func finish() -> String {
    queue.sync {
      drain()
      source.cancel()
      return String(decoding: data, as: UTF8.self)
    }
  }
}

/// Runs a program to its end with no input, collecting what it prints. Past `timeout` its process group gets SIGTERM, then SIGKILL.
func runProcess(_ executable: URL, _ arguments: [String], environment: [String: String], directory: URL, timeout: Duration) async throws -> ProcessResult {
  let process = Process()
  let output = PipeReader()
  let errors = PipeReader()
  process.executableURL = executable
  process.arguments = arguments
  process.environment = environment
  process.currentDirectoryURL = directory
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = output.pipe
  process.standardError = errors.pipe

  let ended = AsyncStream<Int32> { continuation in
    process.terminationHandler = { finished in
      continuation.yield(finished.terminationStatus)
      continuation.finish()
    }
  }

  try process.run()
  // Process starts the child as the leader of its own group, so the negative pid reaches whatever the run started too.
  let group = process.processIdentifier
  let deadline = Task {
    do {
      try await Task.sleep(for: timeout)
    } catch {
      return false
    }

    kill(-group, SIGTERM)

    do {
      try await Task.sleep(for: .seconds(10))
    } catch {
      return true
    }

    kill(-group, SIGKILL)
    return true
  }

  var status: Int32 = -1

  for await code in ended { status = code }

  deadline.cancel()
  let timedOut = await deadline.value
  return ProcessResult(status: status, output: output.finish(), errors: errors.finish(), timedOut: timedOut)
}

/// The environment of the user's login shell, so runs find the same tools a terminal does. launchd starts the agent with almost none.
func loginEnvironment() async -> [String: String] {
  let shell = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_shell) } ?? "/bin/zsh"
  let home = FileManager.default.homeDirectoryForCurrentUser

  let result: ProcessResult

  do {
    result = try await runProcess(URL(filePath: shell), ["-l", "-c", "/usr/bin/env -0"], environment: ["HOME": home.path, "USER": NSUserName(), "SHELL": shell], directory: home, timeout: .seconds(30))
  } catch {
    log.error("Login shell \(shell, privacy: .public) not run: \(error.localizedDescription, privacy: .public)")
    return ProcessInfo.processInfo.environment
  }

  guard result.status == 0, !result.timedOut else { return ProcessInfo.processInfo.environment }

  var environment: [String: String] = [:]

  for entry in result.output.split(separator: "\0") {
    guard let equals = entry.firstIndex(of: "=") else { continue }

    environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
  }

  return environment
}

/// The first executable named `name` on the environment's PATH.
func findExecutable(_ name: String, in environment: [String: String]) -> URL? {
  let folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
  return folders.map { URL(filePath: $0).appending(path: name) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
}
