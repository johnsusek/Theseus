import AppKit
import TheseusCore
import TheseusExtensionKit

/// One extension folder as the app runs it: its build, the newest build loaded, and the lines it logged.
@MainActor
final class LoadedExtension {
  let build: ExtensionBuild
  /// The newest build loaded, nil until one loads.
  private(set) var type: (any TheseusExtension.Type)?
  private(set) var generation = 0
  /// The build that failed to load, and why; the build before it keeps running.
  private(set) var failure: (generation: Int, reason: String)?
  /// What the extension logged, the newest last.
  private(set) var console: [String] = []
  private var observers: [ObjectIdentifier: () -> Void] = [:]

  var folder: URL { build.folder }
  var id: String { build.id }

  init(build: ExtensionBuild) { self.build = build }

  func loaded(_ type: any TheseusExtension.Type, generation: Int) {
    self.type = type
    self.generation = generation
    failure = nil
  }

  func failedToLoad(generation: Int, reason: String) { failure = (generation, reason) }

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
  func settle() async throws -> [CompilerDiagnostic] {
    await build.current()

    switch build.result {
    case .built(_, let generation):
      if let failure, failure.generation == generation { throw ToolFailure("The newest build does not load: \(failure.reason)") }
      guard self.generation == generation else { throw ToolFailure("The newest build has not loaded.") }

      return []
    case .failed(let diagnostics, let output):
      guard type != nil else { throw ToolFailure("The extension does not build:\n\(output)") }

      return diagnostics.filter { $0.severity == .error }
    case .unavailable(let reason):
      throw ToolFailure("The extension cannot be built: \(reason)")
    case nil:
      throw ToolFailure("The extension has not been built.")
    }
  }

  /// The compiler's errors as tool text, file:line first.
  static func text(_ errors: [CompilerDiagnostic]) -> String {
    errors.map { error in (error.file.map { "\($0.path)\(error.line.map { ":\($0)" } ?? ""): " } ?? "") + error.message }.joined(separator: "\n")
  }
}
