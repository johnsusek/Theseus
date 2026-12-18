import Foundation
import Subprocess

/// How the last compile of an extension ended.
public enum ExtensionBuildResult: Equatable, Sendable {
  case built(dylib: URL, generation: Int)
  /// The compiler refused the sources. `output` is everything it printed.
  case failed(diagnostics: [CompilerDiagnostic], output: String)
  /// Nothing can be compiled, as when the developer tools are missing.
  case unavailable(String)
}

/// Compiles one extension folder whenever its Swift files change. A change during a build queues one more build, however many changes
/// there were.
@MainActor
public final class ExtensionBuild {
  public let folder: URL
  /// An extension's folder name, or a native artifact's `artifact-` and address id, so artifact folders of one name never share builds.
  public let id: String
  public let kind: ExtensionSources.Kind
  private let directory: URL
  private unowned let builds: ExtensionBuilds
  public private(set) var result: ExtensionBuildResult?
  public private(set) var isBuilding = false
  /// When the folder last changed, which a tool call waits out before it reads a tab.
  public private(set) var lastChange = ContinuousClock.now
  private var builtStamp: String?
  private var needsBuild = false
  private var watch: Task<Void, Never>?
  private var observers: [ObjectIdentifier: () -> Void] = [:]
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []

  init(folder: URL, id: String, kind: ExtensionSources.Kind, directory: URL, builds: ExtensionBuilds) {
    self.folder = folder
    self.id = id
    self.kind = kind
    self.directory = directory
    self.builds = builds
  }

  /// Calls `changed` whenever a build starts or ends. The folder is watched while anyone observes.
  public func observe(_ observer: AnyObject, changed: @escaping () -> Void) {
    observers[ObjectIdentifier(observer)] = changed
    guard watch == nil else { return }

    watch = Task { [weak self, folder] in
      for await _ in treeChanges(in: folder) { self?.folderChanged() }
    }
  }

  public func stopObserving(_ observer: AnyObject) {
    observers[ObjectIdentifier(observer)] = nil
    guard observers.isEmpty else { return }

    watch?.cancel()
    watch = nil
    needsBuild = false
  }

  /// Returns once the newest files are built. A tool that reads a tab right after an edit calls this, since the folder's own change
  /// event arrives a moment after the write.
  public func current() async {
    guard !observers.isEmpty else { return }

    if isBuilding {
      needsBuild = true
    } else if ExtensionSources.stamp(of: ExtensionSources.files(in: folder)) != builtStamp {
      folderChanged()
    }

    guard isBuilding else { return }

    await withCheckedContinuation { idleWaiters.append($0) }
  }

  private func folderChanged() {
    guard !observers.isEmpty else { return }

    lastChange = .now
    needsBuild = true
    guard !isBuilding else { return }

    isBuilding = true
    Task { await run() }
  }

  private func run() async {
    announce()

    while needsBuild {
      needsBuild = false

      let files = ExtensionSources.files(in: folder)
      let stamp = ExtensionSources.stamp(of: files)
      guard stamp != builtStamp else { continue }

      builtStamp = stamp
      result = await compile(files, generation: builds.nextGeneration())
      announce()
    }

    isBuilding = false
    announce()
    idleWaiters.forEach { $0.resume() }
    idleWaiters = []
  }

  private func announce() {
    for changed in observers.values { changed() }
  }

  private func compile(_ files: [URL], generation: Int) async -> ExtensionBuildResult {
    let entry = directory.appending(path: ExtensionSources.entryFilename)
    let output = directory.appending(path: "\(generation).dylib")

    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data(ExtensionSources.entrySource(kind).utf8).write(to: entry, options: .atomic)

      let arguments = ExtensionSources.compilerArguments(files: files, entry: entry, output: output, module: ExtensionSources.moduleName(id: id, generation: generation), sdk: builds.sdk)
      let compiled = try await Subprocess.run(.path("/usr/bin/xcrun"), arguments: Arguments(arguments), output: .string(limit: 1 << 20), error: .string(limit: 1 << 20))
      let printed = [compiled.standardError, compiled.standardOutput].compactMap(\.self).joined().trimmingCharacters(in: .whitespacesAndNewlines)

      guard compiled.terminationStatus.isSuccess else {
        // xcrun itself failing means there is no compiler to run.
        if printed.hasPrefix("xcrun: error") { return .unavailable(printed) }

        return .failed(diagnostics: ExtensionSources.diagnostics(in: printed, entry: entry, kind: kind), output: printed)
      }

      return .built(dylib: output, generation: generation)
    } catch {
      log.error("Could not compile the extension in \(self.folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return .unavailable(error.localizedDescription)
    }
  }
}

/// The app's extension builds, one per folder. Build numbers count up across every extension for the whole launch, so no two builds
/// loaded into the app share a module name or a file.
@MainActor
public final class ExtensionBuilds {
  let sdk: ExtensionSDK
  private let directory: URL
  private var builds: [String: ExtensionBuild] = [:]
  private var generation = 0

  /// `directory` holds a folder of builds per extension. What an earlier launch left there is removed, since only builds made in this
  /// launch are ever loaded.
  public init(sdk: ExtensionSDK, directory: URL) {
    self.sdk = sdk
    self.directory = directory

    do {
      if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    } catch {
      log.error("Could not clear \(directory.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  func nextGeneration() -> Int {
    generation += 1
    return generation
  }

  /// The build of an extension folder, or with `kind` `.artifact`, of a native artifact's.
  public func build(for folder: URL, kind: ExtensionSources.Kind = .extension) -> ExtensionBuild {
    let folder = folder.standardizedFileURL

    if let build = builds[folder.path] { return build }

    let id = kind == .artifact ? "artifact-" + LocalArtifact.id(for: folder) : folder.lastPathComponent
    let build = ExtensionBuild(folder: folder, id: id, kind: kind, directory: directory.appending(path: id, directoryHint: .isDirectory), builds: self)
    builds[folder.path] = build
    return build
  }
}
