import Foundation

struct ProcessResult: Sendable {
  var status: Int32
  var output: String
  var errors: String
}

/// Runs a program to its end with no input, collecting what it prints.
func runProcess(_ executable: URL, _ arguments: [String], environment: [String: String], directory: URL) async throws -> ProcessResult {
  let process = Process()
  let output = Pipe()
  let errors = Pipe()
  process.executableURL = executable
  process.arguments = arguments
  process.environment = environment
  process.currentDirectoryURL = directory
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = output
  process.standardError = errors

  let ended = AsyncStream<Int32> { continuation in
    process.terminationHandler = { finished in
      continuation.yield(finished.terminationStatus)
      continuation.finish()
    }
  }

  try process.run()
  async let printed = Task.detached { () -> Data in
    do {
      return try output.fileHandleForReading.readToEnd() ?? Data()
    } catch {
      log.error("Output of \(executable.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return Data()
    }
  }.value
  async let failed = Task.detached { () -> Data in
    do {
      return try errors.fileHandleForReading.readToEnd() ?? Data()
    } catch {
      log.error("Error output of \(executable.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return Data()
    }
  }.value
  let (outputData, errorData) = await (printed, failed)
  var status: Int32 = -1

  for await code in ended { status = code }

  return ProcessResult(status: status, output: String(decoding: outputData, as: UTF8.self), errors: String(decoding: errorData, as: UTF8.self))
}

/// The environment of the user's login shell, so runs find the same tools a terminal does. launchd starts the agent with almost none.
func loginEnvironment() async -> [String: String] {
  let shell = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_shell) } ?? "/bin/zsh"
  let home = FileManager.default.homeDirectoryForCurrentUser

  let result: ProcessResult

  do {
    result = try await runProcess(URL(filePath: shell), ["-l", "-c", "/usr/bin/env -0"], environment: ["HOME": home.path, "USER": NSUserName(), "SHELL": shell], directory: home)
  } catch {
    log.error("Login shell \(shell, privacy: .public) not run: \(error.localizedDescription, privacy: .public)")
    return ProcessInfo.processInfo.environment
  }

  guard result.status == 0 else { return ProcessInfo.processInfo.environment }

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
