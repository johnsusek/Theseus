import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Observation

/// What the login shell says about `claude`, with the PATH it searched. Commands are looked up on that PATH, since a GUI app's own has
/// no node or npx.
public enum ClaudeLookup: Sendable {
  /// The shell found `claude` on `searchPath`.
  case found(searchPath: String)
  /// The shell did not find `claude` on `searchPath`.
  case missing(searchPath: String)
  /// The shell did not answer, so commands named without a path go unchecked.
  case unknown
}

/// Asks the login shell once it finds `claude`, and again on each run until then.
private actor ClaudeSearch {
  static let shared = ClaudeSearch()
  private var searchPath: String?

  func lookup() async -> ClaudeLookup {
    if let searchPath { return .found(searchPath: searchPath) }

    do {
      let found = try await ClaudeInstallation.locate().searchPath
      searchPath = found
      return .found(searchPath: found)
    } catch EngineError.executableNotFound(let searchPath) {
      return .missing(searchPath: searchPath)
    } catch {
      log.error("Doctor could not read the login shell's PATH: \(error.localizedDescription, privacy: .public)")
      return .unknown
    }
  }
}

/// The problems Doctor found on its last run.
@MainActor @Observable
public final class DoctorFindings {
  /// The problems the last finished run found.
  public private(set) var problems: [DoctorProblem] = []
  @ObservationIgnored private var isChecking = false

  public init() {}

  /// Checks the user's setup and `projects` off the main actor, unless a run is under way, whose answer is as fresh.
  public func refresh(projects: [URL]) {
    guard !isChecking else { return }

    isChecking = true

    Task {
      let claude = await ClaudeSearch.shared.lookup()
      let home = FileManager.default.homeDirectoryForCurrentUser
      let found = await Task.detached(priority: .utility) {
        DoctorChecks.all(home: home, config: ClaudePaths.configDirectory, globalConfig: ClaudePaths.globalConfig, projects: projects, claude: claude, now: .now)
      }.value
      isChecking = false

      if found != problems { problems = found }
    }
  }
}
