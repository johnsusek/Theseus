import AppKit
@_spi(Host) import TheseusExtensionKit
import TheseusCore

/// Builds extension folders, loads each build into Theseus and makes every project window its own `Main()` of the newest one. It is the
/// only caller of `dlopen`. A loaded build is never unloaded, so each reload leaves the one before mapped until Theseus quits.
@MainActor
final class ExtensionLoader {
  private let builds: ExtensionBuilds
  /// Every extension loaded in this launch, by folder path.
  private var extensions: [String: LoadedExtension] = [:]
  /// Each window's instances, by folder path.
  private var instances: [ObjectIdentifier: [String: ExtensionInstance]] = [:]

  init() {
    let bundle = Bundle.main.bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
    let sdk = ExtensionSDK(modules: bundle.appending(path: "Resources/ExtensionSDK", directoryHint: .isDirectory), frameworks: bundle.appending(path: "Frameworks", directoryHint: .isDirectory))

    builds = ExtensionBuilds(sdk: sdk, directory: URL.cachesDirectory.appending(path: "net.johnsolo.Theseus/Extensions", directoryHint: .isDirectory))
  }

  /// The folder of a project's extensions.
  static func projectFolder(_ project: URL) -> URL { project.appending(path: ".claude/extensions", directoryHint: .isDirectory) }

  /// The folder of the extensions every project window loads.
  static let appFolder = URL.applicationSupportDirectory.appending(path: "Theseus/Extensions", directoryHint: .isDirectory)

  /// The folder an extension id names for a project: the project's own first, then the app-wide one.
  static func folder(id: String, project: URL) -> URL? {
    [projectFolder(project), appFolder].map { $0.appending(path: id, directoryHint: .isDirectory) }.first { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// Whether a folder is one of the places extensions are found, which are the only ones loaded.
  static func isExtensionFolder(_ folder: URL, project: URL) -> Bool {
    let parent = folder.standardizedFileURL.deletingLastPathComponent().path

    return [projectFolder(project), appFolder].contains { $0.standardizedFileURL.path == parent }
  }

  /// The extension in `folder`, building it on first use and watching it for edits from then on.
  func load(_ folder: URL) -> LoadedExtension {
    let folder = folder.standardizedFileURL

    if let loaded = extensions[folder.path] { return loaded }

    let loaded = LoadedExtension(build: builds.build(for: folder))

    extensions[folder.path] = loaded
    loaded.build.observe(self) { [weak self, weak loaded] in
      guard let self, let loaded else { return }

      buildChanged(loaded)
    }
    Task { await loaded.build.current() }
    return loaded
  }

  /// Loads a new build as soon as it is made; one that fails to load leaves the one before running.
  private func buildChanged(_ loaded: LoadedExtension) {
    if case .built(let dylib, let generation) = loaded.build.result, generation > loaded.generation, loaded.failure?.generation != generation {
      do {
        loaded.loaded(try open(dylib), generation: generation)
      } catch {
        loaded.failedToLoad(generation: generation, reason: String(describing: error))
      }
    }

    loaded.announce()
  }

  private struct LoadFailure: Error, CustomStringConvertible {
    let description: String
  }

  /// Each build loads from a path of its own, since `dlopen` returns the image it already holds for a path it knows.
  private func open(_ dylib: URL) throws -> any TheseusExtension.Type {
    guard let handle = dlopen(dylib.path, RTLD_NOW | RTLD_LOCAL) else { throw LoadFailure(description: String(cString: dlerror())) }
    guard let symbol = dlsym(handle, ExtensionSources.entrySymbol) else { throw LoadFailure(description: "\(dylib.path) has no \(ExtensionSources.entrySymbol).") }

    let make = unsafeBitCast(symbol, to: (@convention(c) () -> UnsafeMutableRawPointer).self)

    return Unmanaged<ExtensionBox>.fromOpaque(make()).takeRetainedValue().type
  }

  /// The window's instance of the newest build loaded, made when the window has none or an older one. Its context lasts across reloads.
  func instance(of loaded: LoadedExtension, in window: ProjectWindowController) -> ExtensionInstance? {
    guard let type = loaded.type else { return nil }

    let key = ObjectIdentifier(window)
    let existing = instances[key]?[loaded.folder.path]

    if let existing, existing.generation == loaded.generation { return existing }

    let context = existing?.context ?? TheseusContext(host: WindowExtensionHost(loaded: loaded))
    let instance = ExtensionInstance(main: type.init(), context: context, generation: loaded.generation)

    instances[key, default: [:]][loaded.folder.path] = instance
    return instance
  }

  /// A closing window lets go of its instances.
  func closeWindow(_ window: ProjectWindowController) { instances[ObjectIdentifier(window)] = nil }
}

/// One window's `Main()` of one build, with the context it was given.
@MainActor
final class ExtensionInstance {
  let main: any TheseusExtension
  let context: TheseusContext
  let generation: Int

  init(main: any TheseusExtension, context: TheseusContext, generation: Int) {
    self.main = main
    self.context = context
    self.generation = generation
  }
}

/// What a window does for an extension's context.
@MainActor
final class WindowExtensionHost: ExtensionHost {
  private weak var loaded: LoadedExtension?

  init(loaded: LoadedExtension) { self.loaded = loaded }

  func log(_ line: String) { loaded?.print(line) }
}
