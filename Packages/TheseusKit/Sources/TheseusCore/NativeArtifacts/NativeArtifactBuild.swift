import Foundation
import Subprocess

/// How the last compile of a native artifact ended.
public enum NativeBuildResult: Equatable, Sendable {
  case built(dylib: URL, generation: Int)
  /// The compiler refused the sources. `output` is everything it printed.
  case failed(diagnostics: [CompilerDiagnostic], output: String)
  /// Nothing can be compiled: the developer tools are missing, or the folder is not a native artifact.
  case unavailable(String)
}

/// Compiles one native artifact folder whenever its Swift files change, for every tab that shows it. A change during a build queues
/// one more build, however many changes there were.
@MainActor
public final class NativeArtifactBuild {
  public let folder: URL
  private let directory: URL
  public private(set) var result: NativeBuildResult?
  public private(set) var isBuilding = false
  /// When the folder last changed, which a tool call waits out before it reads the tab.
  public private(set) var lastChange = ContinuousClock.now
  private var generation = 0
  private var builtStamp: String?
  private var needsBuild = false
  private var watch: Task<Void, Never>?
  private var observers: [ObjectIdentifier: () -> Void] = [:]
  private var idleWaiters: [CheckedContinuation<Void, Never>] = []

  init(folder: URL, directory: URL) {
    self.folder = folder
    self.directory = directory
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
  }

  /// Compiles again though no file changed, as after the developer tools are installed.
  public func rebuild() {
    builtStamp = nil
    folderChanged()
  }

  /// Returns once the newest files are built. A tool that reads the tab right after an edit calls this, since the folder's own
  /// change event arrives a moment after the write.
  public func current() async {
    if isBuilding {
      needsBuild = true
    } else if NativeArtifactSources.stamp(of: NativeArtifactSources.files(in: folder)) != builtStamp {
      folderChanged()
    }

    guard isBuilding else { return }

    await withCheckedContinuation { idleWaiters.append($0) }
  }

  private func folderChanged() {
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

      guard LocalArtifact.content(of: folder) != .both else {
        builtStamp = nil
        result = .unavailable(String(localized: .nativeArtifactBothKinds))
        continue
      }

      let files = NativeArtifactSources.files(in: folder)
      let stamp = NativeArtifactSources.stamp(of: files)
      guard stamp != builtStamp else { continue }

      builtStamp = stamp
      generation += 1
      result = await compile(files, generation: generation)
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

  private func compile(_ files: [URL], generation: Int) async -> NativeBuildResult {
    let entry = directory.appending(path: NativeArtifactSources.entryFilename)
    let output = directory.appending(path: "\(generation).dylib")

    do {
      // The first build of a launch clears what the last launch left, whose numbers this one uses again.
      if generation == 1, FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }

      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data(NativeArtifactSources.entrySource.utf8).write(to: entry, options: .atomic)

      let arguments = NativeArtifactSources.compilerArguments(files: files, entry: entry, output: output, generation: generation)
      let compiled = try await Subprocess.run(.path("/usr/bin/xcrun"), arguments: Arguments(arguments), output: .string(limit: 1 << 20), error: .string(limit: 1 << 20))
      let printed = [compiled.standardError, compiled.standardOutput].compactMap(\.self).joined().trimmingCharacters(in: .whitespacesAndNewlines)

      guard compiled.terminationStatus.isSuccess else {
        // xcrun itself failing means there is no compiler to run.
        if printed.hasPrefix("xcrun: error") { return .unavailable(printed) }

        return .failed(diagnostics: NativeArtifactSources.diagnostics(in: printed, entry: entry), output: printed)
      }

      // A helper loads a build right after it is made, so only the build before stays beside the new one.
      for old in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where old.pathExtension == "dylib" {
        if let number = Int(old.deletingPathExtension().lastPathComponent), number < generation - 1 { try FileManager.default.removeItem(at: old) }
      }

      return .built(dylib: output, generation: generation)
    } catch {
      log.error("Could not compile the artifact in \(self.folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return .unavailable(error.localizedDescription)
    }
  }
}

/// The app's builds, one per native artifact folder, which keep their numbering for the whole launch.
@MainActor
public final class NativeArtifactBuilds {
  private let directory: URL
  private var builds: [String: NativeArtifactBuild] = [:]

  /// `directory` holds a folder of compiled builds per artifact.
  public init(directory: URL = URL.cachesDirectory.appending(path: "net.johnsolo.Theseus/NativeArtifacts", directoryHint: .isDirectory)) {
    self.directory = directory
  }

  public func build(for artifact: LocalArtifact) -> NativeArtifactBuild {
    let folder = artifact.folder.standardizedFileURL

    if let build = builds[folder.path] { return build }

    let build = NativeArtifactBuild(folder: folder, directory: directory.appending(path: artifact.id, directoryHint: .isDirectory))
    builds[folder.path] = build
    return build
  }
}
