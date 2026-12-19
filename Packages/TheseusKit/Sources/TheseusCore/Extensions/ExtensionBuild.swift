import Foundation
import Subprocess

/// How the last compile of a native artifact ended.
public enum ExtensionBuildResult: Equatable, Sendable {
  case built(dylib: URL, generation: Int)
  /// The compiler refused the sources. `output` is everything it printed.
  case failed(diagnostics: [CompilerDiagnostic], output: String)
  /// Nothing can be compiled, as when the developer tools are missing.
  case unavailable(String)
}

/// Compiles one native artifact's folder whenever its Swift files change. A change during a build queues one more build, however many
/// changes there were.
@MainActor
public final class ExtensionBuild {
  public let folder: URL
  /// The artifact's id, a hash of its folder's path, so folders of one name never share builds.
  public let id: String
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

  init(folder: URL, id: String, directory: URL, builds: ExtensionBuilds) {
    self.folder = folder
    self.id = id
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
      try Data(ExtensionSources.entrySource.utf8).write(to: entry, options: .atomic)

      let toolchain: ExtensionSources.Toolchain

      do {
        toolchain = try await builds.toolchain()
      } catch {
        return .unavailable(error.localizedDescription)
      }

      let profile = try builds.profile()
      let module = ExtensionSources.moduleName(id: id, generation: generation)
      let arguments = ExtensionSources.compilerArguments(files: files, entry: entry, output: output, module: module, sdk: builds.sdk, toolchain: toolchain, profile: profile, sources: folder, cache: builds.moduleCache)
      let environment = Environment.inherit.updating(["TMPDIR": directory.path + "/"])

      let compiled = try await withThrowingTaskGroup { group in
        group.addTask { try await Subprocess.run(.path("/usr/bin/sandbox-exec"), arguments: Arguments(arguments), environment: environment, output: .string(limit: 1 << 20), error: .string(limit: 1 << 20)) }
        group.addTask {
          try await Task.sleep(for: ExtensionBuilds.timeLimit)
          throw ToolFailure("The compile ran past \(ExtensionBuilds.timeLimit) and was stopped.")
        }

        // The first to finish wins; cancelling the other stops the compiler or the timer.
        defer { group.cancelAll() }

        return try await group.next()!
      }
      let printed = [compiled.standardError, compiled.standardOutput].compactMap(\.self).joined().trimmingCharacters(in: .whitespacesAndNewlines)

      guard compiled.terminationStatus.isSuccess else { return .failed(diagnostics: ExtensionSources.diagnostics(in: printed, entry: entry), output: printed) }

      return .built(dylib: output, generation: generation)
    } catch {
      log.error("Could not compile the artifact in \(self.folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return .unavailable(error.localizedDescription)
    }
  }
}

/// The app's native artifact builds, one per folder. Build numbers count up across every artifact for the whole launch, so no two
/// builds loaded into the runner share a module name or a file.
@MainActor
public final class ExtensionBuilds {
  let sdk: ExtensionSDK
  private let directory: URL
  private var builds: [String: ExtensionBuild] = [:]
  private var generation = 0

  /// `directory` holds a folder of builds per artifact. What an earlier launch left there is removed, since only builds made in this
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

  nonisolated static let timeLimit = Duration.seconds(60)

  /// Clang modules the compiler builds from the SDK, shared by every artifact's compile.
  var moduleCache: URL { directory.appending(path: "ModuleCache", directoryHint: .isDirectory) }

  private var found: ExtensionSources.Toolchain?

  /// The compiler and SDK, looked up once a launch.
  func toolchain() async throws -> ExtensionSources.Toolchain {
    if let found { return found }

    async let swiftc = xcrun(["--sdk", "macosx", "--find", "swiftc"])
    async let sdk = xcrun(["--sdk", "macosx", "--show-sdk-path"])
    let toolchain = ExtensionSources.Toolchain(swiftc: URL(filePath: try await swiftc), sdk: URL(filePath: try await sdk, directoryHint: .isDirectory))

    found = toolchain
    return toolchain
  }

  private func xcrun(_ arguments: [String]) async throws -> String {
    let result = try await Subprocess.run(.path("/usr/bin/xcrun"), arguments: Arguments(arguments), output: .string(limit: 1 << 16), error: .string(limit: 1 << 16))
    let printed = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)

    guard result.terminationStatus.isSuccess, !printed.isEmpty else { throw ToolFailure(result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)) }

    return printed
  }

  /// The sandbox profile, written beside the builds.
  func profile() throws -> URL {
    let file = directory.appending(path: "compile.sb")

    try FileManager.default.createDirectory(at: moduleCache, withIntermediateDirectories: true)
    try Data(ExtensionSources.compileProfile.utf8).write(to: file, options: .atomic)
    return file
  }

  public func build(for folder: URL) -> ExtensionBuild {
    let folder = folder.standardizedFileURL

    if let build = builds[folder.path] { return build }

    let id = LocalArtifact.id(for: folder)
    let build = ExtensionBuild(folder: folder, id: id, directory: directory.appending(path: id, directoryHint: .isDirectory), builds: self)
    builds[folder.path] = build
    return build
  }
}
