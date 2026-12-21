import ClaudeEngine
import Foundation
import Subprocess
import System

/// The login shell's PATH, read once: a GUI app's own has no node or python.
@MainActor private var loginSearchPath: String?

/// Runs `script` with zsh in `directory`, on the login shell's PATH, with both of its outputs appended to `log`, whose path the script also gets as `THESEUS_LOG`.
/// The process leads a session of its own, so `stopProcessGroups` reaches everything it spawned. Returns its process id once it runs;
/// `ended` gets its exit code, a signal counted as 128 plus its number as shells do, or the error that kept it from starting.
@MainActor
public func startLogged(_ script: String, arguments: [String] = [], in directory: URL, log: URL, environment: [Environment.Key: String?] = [:], ended: @escaping @MainActor (Result<Int32, Error>) -> Void) async throws -> pid_t {
  if loginSearchPath == nil { loginSearchPath = try await ClaudeInstallation.locate().searchPath }

  var options = PlatformOptions()
  options.createSession = true

  var overrides = environment
  overrides["PATH"] = loginSearchPath
  overrides["THESEUS_LOG"] = log.path

  let (launchStream, launched) = AsyncThrowingStream.makeStream(of: pid_t.self)

  Task {
    do {
      let outcome = try await run(.path("/bin/zsh"), arguments: Arguments(["-c", "exec >>\"$THESEUS_LOG\" 2>&1\n" + script] + arguments), environment: .inherit.updating(overrides), workingDirectory: FilePath(directory.path), platformOptions: options, input: .none, output: .discarded, error: .discarded) { execution in
        launched.yield(execution.processIdentifier.value)
        launched.finish()
      }

      switch outcome.terminationStatus {
      case .exited(let code): ended(.success(code))
      case .signaled(let signal): ended(.success(128 + signal))
      }
    } catch {
      launched.finish(throwing: error)
      ended(.failure(error))
    }
  }

  for try await processId in launchStream { return processId }

  throw ToolFailure("zsh did not start.")
}

/// Sends SIGTERM to each process group, waits until every one has exited or `grace` passes, then sends SIGKILL to what is left.
public func stopProcessGroups(_ groups: [pid_t], grace: Duration) async {
  var left = groups.filter { kill(-$0, SIGTERM) == 0 }
  let deadline = ContinuousClock.now + grace

  while !left.isEmpty, ContinuousClock.now < deadline {
    do {
      try await Task.sleep(for: .milliseconds(50))
    } catch {
      break
    }

    left = left.filter { kill(-$0, 0) == 0 }
  }

  for group in left { kill(-group, SIGKILL) }
}
