import AppKit
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// One native artifact folder as the app runs it: its build, what the newest build loaded in the runner declares, and the lines it
/// logged.
@MainActor
final class LoadedExtension {
  let build: ExtensionBuild
  /// The manifest's name, read again whenever a build loads.
  private(set) var name: String
  /// The newest build's tabs and lists as the runner read them, nil until a build loads in the running runner.
  private(set) var contents: RunnerContents?
  /// The sidebar lists the newest loaded build declared, kept when the runner exits so their segments stay and show why it stopped.
  private(set) var lists: [TheseusExtensionKit.Mount] = []
  private(set) var generation = 0
  /// The newest build sent to the runner, loaded or not.
  var requested = 0
  /// The build that failed to load, and why; the build before it keeps running.
  private(set) var failure: (generation: Int, reason: String)?
  /// What the artifact logged, the newest last.
  private(set) var console: [String] = []
  /// Nothing shows the artifact, so it holds no runner and its builds wait. A tab or list showing it, or `show_artifact`, wakes it.
  var parked = true
  var capacityLimited = false
  var visiblePages: Set<ObjectIdentifier> = []
  /// The tabs and lists that show the artifact now. When the last one goes, the artifact gives up its runner.
  var pages = 0
  var toolUses = 0
  var idleTask: Task<Void, Never>?
  var inUse: Bool { pages > 0 || toolUses > 0 }
  var lastInput: [String: ContinuousClock.Instant] = [:]
  var askingToOpenLink = false
  /// When a tab or list last showed it, which picks the artifact that gives up its runner when every runner is taken.
  var lastShown = Date.distantPast
  /// Lines logged in the current second, so a looping artifact cannot flood the console.
  var logBudget = (second: 0, count: 0)
  private var observers: [ObjectIdentifier: () -> Void] = [:]

  var folder: URL { build.folder }
  var id: String { build.id }

  init(build: ExtensionBuild, name: String) {
    self.build = build
    self.name = name
  }

  func loaded(_ contents: RunnerContents, generation: Int, name: String) {
    self.contents = contents
    self.name = name
    lists = contents.lists
    self.generation = generation
    failure = nil
  }

  func failedToLoad(generation: Int, reason: String) { failure = (generation, reason) }

  /// The runner exited, so nothing of this artifact runs until a build loads in the next one.
  func runnerExited() {
    lastInput.removeAll()
    contents = nil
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

  /// Waits until the newest files are built and that build is loaded. Returns the compiler's errors when the build failed, in which
  /// case the build before keeps running; throws when nothing runs at all. `evenIfHeld` builds an app whose builds wait for a turn.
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
      guard contents != nil else { throw ToolFailure("The artifact does not build:\n\(output)") }

      return diagnostics.filter { $0.severity == .error }
    case .unavailable(let reason):
      throw ToolFailure("The artifact cannot be built: \(reason)")
    case nil:
      throw ToolFailure("The artifact has not been built.")
    }
  }

  /// The compiler's errors as tool text, file:line first.
  static func text(_ errors: [CompilerDiagnostic]) -> String {
    errors.map { error in (error.file.map { "\($0.path)\(error.line.map { ":\($0)" } ?? ""): " } ?? "") + error.message }.joined(separator: "\n")
  }
}
