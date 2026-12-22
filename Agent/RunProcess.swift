import Foundation
import Subprocess
import System

struct ProcessResult: Sendable {
  var succeeded: Bool
  var output: String
  var errors: String
  /// The deadline passed and the process's group was stopped.
  var timedOut: Bool
}

/// Runs a program to its end with no input, collecting what it prints. It returns when the program ends, even while a background child
/// it started still holds its output open. Past `timeout` its process group gets SIGTERM, then SIGKILL 10 seconds later. More than 64 MB on
/// either stream stops the run and throws.
func runProcess(_ executable: URL, _ arguments: [String], environment: [String: String], directory: URL, timeout: Duration) async throws -> ProcessResult {
  var options = PlatformOptions()
  // Its own group, so the teardown reaches whatever the run started too.
  options.processGroupID = 0
  options.teardownSequence = [
    .send(signal: .terminate, toProcessGroup: true, allowedDurationToNextStep: .seconds(10)),
    .send(signal: .kill, toProcessGroup: true, allowedDurationToNextStep: .seconds(1))
  ]
  let execution = Task {
    try await run(.path(FilePath(executable.path)), arguments: Arguments(arguments), environment: .custom(Dictionary(uniqueKeysWithValues: environment.map { (Environment.Key(stringLiteral: $0.key), $0.value) })), workingDirectory: FilePath(directory.path), platformOptions: options, input: .none, output: .string(limit: 64 << 20), error: .string(limit: 64 << 20))
  }
  // Cancelling the run starts its teardown.
  let deadline = Task {
    do {
      try await Task.sleep(for: timeout)
    } catch {
      return false
    }

    execution.cancel()
    return true
  }
  defer { deadline.cancel() }

  let result = try await execution.value
  deadline.cancel()
  return ProcessResult(succeeded: result.terminationStatus.isSuccess, output: result.standardOutput, errors: result.standardError, timedOut: await deadline.value)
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

  guard result.succeeded, !result.timedOut else { return ProcessInfo.processInfo.environment }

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
