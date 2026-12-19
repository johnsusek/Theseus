import AppKit
import TheseusCore

/// One extension folder as the app runs it: its build, what the newest build loaded in the runner declares, and the lines it logged.
@MainActor
final class LoadedExtension {
  let build: ExtensionBuild
  /// The newest build's name and tabs as the runner read them, nil until a build loads in the running runner.
  private(set) var contents: RunnerContents?
  /// The sidebar lists the newest loaded build declared, kept when the runner exits so their segments stay and show why it stopped.
  private(set) var lists: [RunnerContents.Item] = []
  private(set) var generation = 0
  /// The newest build sent to the runner, loaded or not.
  var requested = 0
  /// The build that failed to load, and why; the build before it keeps running.
  private(set) var failure: (generation: Int, reason: String)?
  /// What the extension logged, the newest last.
  private(set) var console: [String] = []
  private var observers: [ObjectIdentifier: () -> Void] = [:]

  var folder: URL { build.folder }
  var id: String { build.id }
  /// What tool replies call it.
  var noun: String { build.kind == .artifact ? "native artifact" : "extension" }

  init(build: ExtensionBuild) { self.build = build }

  func loaded(_ contents: RunnerContents, generation: Int) {
    self.contents = contents
    lists = contents.lists
    self.generation = generation
    failure = nil
  }

  func failedToLoad(generation: Int, reason: String) { failure = (generation, reason) }

  /// The runner exited, so nothing of this extension runs until a build loads in the next one.
  func runnerExited() {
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
  /// case the build before keeps running; throws when nothing runs at all.
  func settle(check: () throws -> Void) async throws -> [CompilerDiagnostic] {
    await build.current()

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
      guard contents != nil else { throw ToolFailure("The \(noun) does not build:\n\(output)") }

      return diagnostics.filter { $0.severity == .error }
    case .unavailable(let reason):
      throw ToolFailure("The \(noun) cannot be built: \(reason)")
    case nil:
      throw ToolFailure("The \(noun) has not been built.")
    }
  }

  /// The compiler's errors as tool text, file:line first.
  static func text(_ errors: [CompilerDiagnostic]) -> String {
    errors.map { error in (error.file.map { "\($0.path)\(error.line.map { ":\($0)" } ?? ""): " } ?? "") + error.message }.joined(separator: "\n")
  }
}
