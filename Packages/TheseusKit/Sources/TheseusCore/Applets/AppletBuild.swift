import Foundation
import Subprocess
import System
import TheseusStorage

/// How the last compile of an applet ended.
public enum AppletBuildResult: Equatable, Sendable {
  /// The compile made `dylib`, the build numbered `generation` in this launch.
  case built(dylib: URL, generation: Int)
  /// The compiler refused the sources. `output` is everything it printed.
  case failed(diagnostics: [CompilerDiagnostic], output: String)
  /// Nothing can be compiled, as when the compiler cannot be found.
  case unavailable(String)
  /// Neither the Command Line Tools nor Xcode is installed.
  case toolsMissing

  /// What a tab says while the developer tools are missing.
  public static let toolsMissingTitle = String(localized: .appletToolsMissingTitle)
  public static let toolsMissingDetail = String(localized: .appletToolsMissingDetail)
  /// What Claude's tools say while the developer tools are missing.
  public static let toolsMissingReply = "The applet cannot be built: neither the Command Line Tools nor Xcode is installed. Running xcode-select --install opens Apple's installer, which asks the user."
}

/// Compiles one applet's folder whenever its Swift files change. A change during a build queues one more build, however many
/// changes there were.
@MainActor
public final class AppletBuild {
  /// The applet's folder, standardized.
  public let folder: URL
  /// The applet's id, a hash of its folder's path, so folders of one name never share builds.
  public let id: String
  private let directory: URL
  private unowned let builds: AppletBuilds
  /// How the last compile ended, nil before the first one.
  public private(set) var result: AppletBuildResult?
  /// Whether a compile runs now.
  public private(set) var isBuilding = false
  /// `result` was built from the folder's current sources. False after a cold start until `current()` checks, and during a build.
  public var isCurrent: Bool { verified && !isBuilding }
  private var latestBuild: URL?
  private var retained: [URL: Int] = [:]
  public private(set) var sourceHashes: [String: String]?
  public var authorized: @MainActor ([String: String]) -> Bool = { _ in false }
  private var needsRebuild = false
  private var needsBuild = false
  /// The sources were compared with the approved hashes since observing began, so `result` matches the folder as of that check.
  private var verified = false
  private var observers: [ObjectIdentifier: () -> Void] = [:]
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []
  /// While held, changed sources wait: `current()` and `rebuild()` start nothing, and only `current(evenIfHeld: true)` builds. A build
  /// already running finishes.
  public var isHeld = false

  init(folder: URL, id: String, directory: URL, builds: AppletBuilds) {
    self.folder = folder
    self.id = id
    self.directory = directory
    self.builds = builds
  }

  /// Calls `changed` whenever a build starts or ends.
  public func observe(_ observer: AnyObject, changed: @escaping () -> Void) {
    observers[ObjectIdentifier(observer)] = changed
  }

  var isObserved: Bool { !observers.isEmpty }

  /// Stops calling `observer`'s closure. Once no observer is left, changes no longer start builds.
  public func stopObserving(_ observer: AnyObject) {
    observers[ObjectIdentifier(observer)] = nil
    guard observers.isEmpty else { return }

    needsBuild = false
    verified = false
  }

  /// Returns once the newest files are built. A tool that reads a tab right after an edit calls this before the folder watcher sees the write.
  public func current(evenIfHeld: Bool = false) async {
    guard !observers.isEmpty, evenIfHeld || !isHeld else { return }

    if isBuilding || needsRebuild || !verified || (try? Library.Item.sourceHashes(in: folder)) != sourceHashes {
      folderChanged()
    }

    guard isBuilding else { return }

    await withCheckedContinuation { idleWaiters.append($0) }
  }

  /// Compiles the folder again even when its sources did not change, unless ``isHeld``.
  public func rebuild() {
    needsRebuild = true
    guard !isHeld else { return }

    folderChanged()
  }

  private func folderChanged() {
    guard !observers.isEmpty else { return }

    needsBuild = true
    guard !isBuilding else { return }

    isBuilding = true
    Task { await run() }
  }

  private func run() async {
    announce()

    while needsBuild {
      needsBuild = false

      let snapshot: AppletSnapshot

      do {
        snapshot = try AppletSnapshot(in: folder)
      } catch {
        sourceHashes = nil
        result = .unavailable(error.localizedDescription)
        break
      }

      guard authorized(snapshot.hashes) else {
        sourceHashes = nil
        result = nil
        break
      }

      guard needsRebuild || snapshot.hashes != sourceHashes else { continue }

      needsRebuild = false
      sourceHashes = snapshot.hashes
      let next = await compile(snapshot, generation: builds.nextGeneration())

      guard authorized(snapshot.hashes), (try? Library.Item.sourceHashes(in: folder)) == snapshot.hashes else {
        if case .built(let dylib, _) = next { prune(dylib) }

        sourceHashes = nil
        result = nil
        continue
      }

      if case .built(let dylib, _) = next {
        let previous = latestBuild
        latestBuild = dylib
        if let previous { prune(previous) }
      }

      switch next {
      case .unavailable, .toolsMissing: sourceHashes = nil
      case .built, .failed: break
      }

      result = next
      announce()
    }

    isBuilding = false
    // A build that ends after the last observer left is not verified: the sources can change unwatched until the next observer.
    verified = !observers.isEmpty
    announce()
    idleWaiters.forEach { $0.resume() }
    idleWaiters = []
  }

  /// Keeps a scheduled load's source file until the load finishes.
  public func retain(_ dylib: URL) -> (@MainActor () -> Void)? {
    guard latestBuild == dylib else { return nil }

    retained[dylib, default: 0] += 1

    return {
      if self.retained[dylib] == 1 { self.retained[dylib] = nil } else { self.retained[dylib]? -= 1 }
      self.prune(dylib)
    }
  }

  /// Drops `dylib` when it is the newest build, as after a failed load, so the next ``current(evenIfHeld:)`` compiles again.
  public func reject(_ dylib: URL) {
    guard latestBuild == dylib else { return }

    latestBuild = nil
    if !isBuilding { sourceHashes = nil }
    prune(dylib)
  }

  private func prune(_ dylib: URL) {
    guard latestBuild != dylib, retained[dylib] == nil else { return }

    do {
      try FileManager.default.removeItem(at: dylib)
    } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Could not remove a compiler output: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func announce() {
    for changed in observers.values { changed() }
  }

  private func compile(_ snapshot: AppletSnapshot, generation: Int) async -> AppletBuildResult {
    let entry = directory.appending(path: AppletSources.entryFilename)
    let output = directory.appending(path: "\(generation).dylib")

    var compiledSuccessfully = false
    defer { if !compiledSuccessfully { prune(output) } }

    // swiftc drops the "./" before a file's path when it starts the frontend, which then reads a leading - or @ as an option.
    let files = snapshot.files.keys.filter { $0 != Library.Item.appletManifest }.map { folder.appending(path: $0) }
    let optionLike = files.filter { file in file.path.dropFirst(folder.path.count + 1).first.map { "-@".contains($0) } == true }

    if !optionLike.isEmpty {
      return .failed(diagnostics: optionLike.map { CompilerDiagnostic(file: $0, severity: .error, message: "A file or folder name that starts with - or @ cannot be compiled.") }, output: "")
    }

    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data(AppletSources.entrySource.utf8).write(to: entry, options: .atomic)

      guard await builds.developerToolsInstalled() else { return .toolsMissing }

      let toolchain: AppletSources.Toolchain

      do {
        toolchain = try await builds.toolchain()
      } catch {
        return .unavailable(error.localizedDescription)
      }

      let staging = directory.appending(path: "Sources-\(generation)", directoryHint: .isDirectory)
      let staged = try snapshot.stage(in: staging)
      defer {
        do {
          try FileManager.default.removeItem(at: staging)
        } catch {
          log.error("Could not remove staged applet sources: \(error.localizedDescription, privacy: .public)")
        }
      }

      let profile = try builds.profile()
      let module = AppletSources.moduleName(id: id, generation: generation)
      let arguments = AppletSources.compilerArguments(files: staged, entry: entry, output: output, module: module, sdk: builds.sdk, toolchain: toolchain, profile: profile, sources: staging, cache: builds.moduleCache)
      let environment = Environment.inherit.updating(["TMPDIR": directory.path + "/"])
      let sources = FilePath(staging.path)

      let compiled = try await withThrowingTaskGroup { group in
        group.addTask { try await Subprocess.run(.path("/usr/bin/sandbox-exec"), arguments: Arguments(arguments), environment: environment, workingDirectory: sources, output: .string(limit: 1 << 20), error: .string(limit: 1 << 20)) }
        group.addTask {
          try await Task.sleep(for: AppletBuilds.timeLimit)
          throw ToolFailure("The compile ran past \(AppletBuilds.timeLimit) and was stopped.")
        }

        // The first to finish wins; cancelling the other stops the compiler or the timer.
        defer { group.cancelAll() }

        return try await group.next()!
      }
      let printed = [compiled.standardError, compiled.standardOutput].compactMap(\.self).joined().trimmingCharacters(in: .whitespacesAndNewlines)

      if !compiled.terminationStatus.isSuccess {
        let sourceErrors = AppletSources.diagnostics(in: printed, folder: folder, files: files + [entry]).contains { $0.severity == .error && $0.file != nil }
        guard sourceErrors else { return .unavailable(printed.isEmpty ? "The Swift compiler stopped without reporting an error." : printed) }

        return .failed(diagnostics: AppletSources.diagnostics(in: printed, folder: folder, files: files, entry: entry), output: printed)
      }

      compiledSuccessfully = true
      return .built(dylib: output, generation: generation)
    } catch {
      log.error("Could not compile the applet in \(self.folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return .unavailable(error.localizedDescription)
    }
  }
}

/// One process's applet builds, one per folder. Build numbers count up across every applet for the whole launch, so no two
/// builds loaded into the runner share a module name or a file.
@MainActor
public final class AppletBuilds {
  /// The module cache every applet build shares.
  public static let moduleCache = AppPaths.caches.appending(path: "AppletModules", directoryHint: .isDirectory)

  let sdk: AppletSDK
  private let directory: URL
  /// Clang modules the compiler builds from the SDK, shared by every applet's compile.
  let moduleCache: URL
  private var builds: [String: AppletBuild] = [:]
  private var generation: Int

  /// `directory` holds a folder of builds per applet. What an earlier launch left there is removed, since only builds made in this
  /// launch are ever loaded. `moduleCache` sits outside it and is kept, since building it takes the first compile several seconds.
  /// Builds are numbered from `generation` up, for a host whose applets' processes outlive it with earlier builds still loaded.
  public init(sdk: AppletSDK, directory: URL, moduleCache: URL, after generation: Int = 0) {
    self.sdk = sdk
    self.directory = directory
    self.moduleCache = moduleCache
    self.generation = generation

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

  private var found: AppletSources.Toolchain?
  private var toolsFound = false
  private var toolsWatch: Task<Void, Never>?

  /// Whether `xcode-select` finds the Command Line Tools or Xcode. Asked before `xcrun`, whose shim would open Apple's installer
  /// with no word from Theseus.
  func developerToolsInstalled() async -> Bool {
    if toolsFound { return true }

    do {
      let result = try await Subprocess.run(.path("/usr/bin/xcode-select"), arguments: ["-p"], output: .discarded, error: .discarded)

      toolsFound = result.terminationStatus.isSuccess
    } catch {
      log.error("Could not run xcode-select: \(error.localizedDescription, privacy: .public)")
    }

    if !toolsFound { watchForTools() }

    return toolsFound
  }

  /// Checks for the tools while any applet waits for them, and builds those applets again once they arrive.
  private func watchForTools() {
    guard toolsWatch == nil else { return }

    toolsWatch = Task { [weak self] in
      while true {
        do {
          try await Task.sleep(for: .seconds(10))
        } catch {
          return
        }

        guard let self else { return }

        if !toolsFound {
          guard !waitingForTools.isEmpty else {
            toolsWatch = nil
            return
          }

          do {
            let result = try await Subprocess.run(.path("/usr/bin/xcode-select"), arguments: ["-p"], output: .discarded, error: .discarded)

            toolsFound = result.terminationStatus.isSuccess
          } catch {
            log.error("Could not run xcode-select: \(error.localizedDescription, privacy: .public)")
          }

          guard toolsFound else { continue }
        }

        // Listed after the check, since a build can end without tools while it runs.
        toolsWatch = nil
        waitingForTools.forEach { $0.rebuild() }
        return
      }
    }
  }

  /// Builds whose last compile found no developer tools, among those still observed: an unobserved one checks again when observed.
  private var waitingForTools: [AppletBuild] { builds.values.filter { $0.isObserved && $0.result == .toolsMissing } }

  /// Opens Apple's installer for the Command Line Tools, which asks the user and downloads them.
  public static func installDeveloperTools() async {
    do {
      let result = try await Subprocess.run(.path("/usr/bin/xcode-select"), arguments: ["--install"], output: .discarded, error: .string(limit: 1 << 12))

      if !result.terminationStatus.isSuccess { log.error("xcode-select --install failed: \(result.standardError ?? "", privacy: .public)") }
    } catch {
      log.error("Could not run xcode-select --install: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// The compiler and SDK, looked up once a launch.
  func toolchain() async throws -> AppletSources.Toolchain {
    if let found { return found }

    async let swiftc = xcrun(["--sdk", "macosx", "--find", "swiftc"])
    async let sdk = xcrun(["--sdk", "macosx", "--show-sdk-path"])
    let toolchain = AppletSources.Toolchain(swiftc: URL(filePath: try await swiftc), sdk: URL(filePath: try await sdk, directoryHint: .isDirectory))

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
    try Data(AppletSources.compileProfile.utf8).write(to: file, options: .atomic)
    return file
  }

  /// The one build object for `folder`, made on first use.
  public func build(for folder: URL) -> AppletBuild {
    let folder = folder.standardizedFileURL

    if let build = builds[folder.path] { return build }

    let id = Library.Item.id(for: folder)
    let build = AppletBuild(folder: folder, id: id, directory: directory.appending(path: id, directoryHint: .isDirectory), builds: self)
    builds[folder.path] = build
    return build
  }
}
