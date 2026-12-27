import AppKit
import TheseusCore

/// One applet folder as the applet runs it: its build, what the newest build loaded in the runner declares, and the lines it
/// logged.
@MainActor
final class LoadedApplet {
  let build: AppletBuild
  /// The manifest's name, read again whenever a build loads or the applet starts.
  var name: String
  /// The newest build's tabs as the runner read them, nil until a build loads in the running runner.
  private(set) var contents: RunnerContents?
  private(set) var generation = 0
  private(set) var loadedHashes: [String: String]?
  /// The newest build sent to the runner, loaded or not.
  var requested = 0
  /// The build that failed to load, and why; the build before it keeps running.
  private(set) var failure: (generation: Int, reason: String)?
  /// What the applet logged, the newest last.
  private(set) var console: [String] = []
  /// Nothing shows the applet, so it holds no runner and its builds wait. A tab showing it, or `show_applet`, wakes it.
  var parked = true
  var capacityLimited = false
  var visiblePages: Set<ObjectIdentifier> = []
  /// The tabs that show the applet now. When the last one goes, the applet gives up its runner.
  var pages = 0
  var toolUses = 0
  var idleTask: Task<Void, Never>?
  var inUse: Bool { pages > 0 || toolUses > 0 }
  var input = AppletInputGate()
  var isAskingForConsent = false
  var isPickingFiles = false
  /// When a tab last showed it, which picks the applet that gives up its runner when every runner is taken.
  var lastShown = Date.distantPast
  /// Lines logged in the current second, so a looping applet cannot flood the console.
  var logBudget = (second: 0, count: 0)
  /// Sends to Claude in the current minute.
  var sendBudget = (minute: 0, count: 0)
  private var observers: [ObjectIdentifier: () -> Void] = [:]

  var folder: URL { build.folder }
  var id: String { build.id }

  init(build: AppletBuild, name: String) {
    self.build = build
    self.name = name
  }

  func loaded(_ contents: RunnerContents, generation: Int, name: String) {
    self.contents = contents
    loadedHashes = build.sourceHashes
    self.name = name
    self.generation = generation
    failure = nil
  }

  func failedToLoad(generation: Int, reason: String) { failure = (generation, reason) }

  /// The runner exited, so nothing of this applet runs until a build loads in the next one.
  func runnerExited() {
    input = AppletInputGate()
    contents = nil
    loadedHashes = nil
    console.removeAll()
    logBudget = (second: 0, count: 0)
    generation = 0
    requested = 0
    failure = nil
  }

  func print(_ line: String) {
    console.append(line)

    if console.count > 500 { console.removeFirst(console.count - 500) }
  }

  /// Calls `changed` whenever a build starts or ends, or a new build loads.
  func observe(_ observer: AnyObject, changed: @escaping () -> Void) { observers[ObjectIdentifier(observer)] = changed }

  func stopObserving(_ observer: AnyObject) { observers[ObjectIdentifier(observer)] = nil }

  func announce() {
    for changed in observers.values { changed() }
  }

  /// Only local callers can display diagnostics in place of the applet. Page tools must stop before accessing a scene.
  func withBuildResult<Result>(_ errors: [CompilerDiagnostic], forClaude: Bool, work: ([CompilerDiagnostic]) async throws -> Result) async throws -> Result {
    if forClaude, !errors.isEmpty { throw ToolFailure("The newest build failed:\n\(errors.toolText)") }

    return try await work(errors)
  }

  /// Waits for the newest build to load or returns its compiler errors.
  func settle(evenIfHeld: Bool = false, check: () throws -> Void) async throws -> [CompilerDiagnostic] {
    await build.current(evenIfHeld: evenIfHeld)

    try check()

    switch build.result {
    case .built(_, let generation):
      for _ in 0..<100 where self.generation < generation && failure?.generation != generation {
        try await Task.sleep(for: .milliseconds(50))
        try check()
      }

      if let failure, failure.generation == generation { throw ToolFailure("The newest build does not load: \(failure.reason)") }
      guard self.generation == generation else { throw ToolFailure("The newest build has not loaded.") }

      return []
    case .failed(let diagnostics, let output):
      let errors = diagnostics.filter { $0.severity == .error }
      guard !errors.isEmpty else { throw ToolFailure("The applet does not build:\n\(output)") }

      return errors
    case .unavailable(let reason):
      throw ToolFailure("The applet cannot be built: \(reason)")
    case .toolsMissing:
      throw ToolFailure(AppletBuildResult.toolsMissingReply)
    case nil:
      throw ToolFailure("The applet has not been built.")
    }
  }
}
