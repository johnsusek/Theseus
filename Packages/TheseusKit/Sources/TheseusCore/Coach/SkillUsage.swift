import ClaudeEngine
import Foundation
import Observation
import Subprocess
import System

/// What `claude -p /skill-doctor` last printed: each skill's listing cost and recent use, and plugins that go unused.
@MainActor @Observable
public final class SkillUsage {
  public enum State: Equatable, Sendable {
    case idle, running
    case report(String)
    case failed(String)
  }

  public private(set) var state = State.idle
  @ObservationIgnored private var installation: ClaudeInstallation?
  @ObservationIgnored private var folder: URL?

  public init() {}

  /// Runs the command in `folder`, whose project skills it counts, unless a run there is under way. The run saves no conversation.
  public func refresh(in folder: URL) {
    if state == .running, folder == self.folder { return }

    self.folder = folder
    state = .running

    Task {
      let found = await run(in: folder)
      guard folder == self.folder else { return }

      state = found
    }
  }

  private func run(in folder: URL) async -> State {
    do {
      let claude: ClaudeInstallation

      if let installation {
        claude = installation
      } else {
        claude = try await ClaudeInstallation.locate()
        installation = claude
      }

      var environment: [Environment.Key: String?] = [:]

      if let path = Environment.Key(rawValue: "PATH") { environment[path] = claude.searchPath }

      let result = try await Subprocess.run(.path(FilePath(claude.executable.path)), arguments: ["-p", "/skill-doctor", "--no-session-persistence"], environment: .inherit.updating(environment), workingDirectory: FilePath(folder.path), output: .string(limit: 1 << 20), error: .string(limit: 1 << 16))
      let output = (result.standardOutput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard result.terminationStatus.isSuccess, !output.isEmpty else {
        let reason = (result.standardError ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        log.error("/skill-doctor failed: \(reason, privacy: .public)")
        return .failed(reason.isEmpty ? "\(result.terminationStatus)" : reason)
      }

      return .report(output)
    } catch {
      log.error("/skill-doctor did not run: \(error.localizedDescription, privacy: .public)")
      return .failed(error.localizedDescription)
    }
  }
}
