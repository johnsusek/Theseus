import Foundation
import TheseusStorage

/// The artifact folders opened so far, kept across launches so an `artifact://` or `mount://` address finds its folder again, and the
/// library of applets every project sees.
@MainActor
public final class LocalArtifacts {
  private let defaultsKey = "localArtifactFolders"

  /// The applets that belong to the user rather than one project, each in `<id>/applet/`. Theseus keeps its records of artifacts and
  /// applets here too, outside every project.
  nonisolated public static let library = AppPaths.support.appending(path: "Applets", directoryHint: .isDirectory)

  private var registered: Set<String> = []
  private var byId: [String: URL] = [:]

  /// Registers a folder as an applet or a web artifact, writing its manifest when it has none.
  public func open(_ folder: URL, applet: Bool) throws -> LocalArtifact {
    register(try LocalArtifact.adopt(LocalArtifact.canonicalFolder(folder), applet: applet))
  }

  /// Registers an existing artifact without writing its manifest.
  @discardableResult
  public func register(_ folder: URL) throws -> LocalArtifact {
    register(try LocalArtifact.read(LocalArtifact.canonicalFolder(folder)))
  }

  private func register(_ artifact: LocalArtifact) -> LocalArtifact {
    let folder = artifact.folder
    byId[artifact.id] = folder

    if !Self.isInLibrary(folder), registered.insert(folder.path).inserted { saveRegistered() }

    return artifact
  }

  /// The folder an address's artifact id names: a registered one, or one in the library.
  public func folder(id: String) -> URL? { byId[id] }

  /// Drops a folder from the registered artifacts, so its address no longer finds it.
  public func forget(_ folder: URL) {
    byId[LocalArtifact.id(for: folder)] = nil

    if registered.remove(LocalArtifact.canonicalFolder(folder).path) != nil { saveRegistered() }
  }

  private func saveRegistered() { UserDefaults.standard.set(registered.sorted(), forKey: defaultsKey) }

  /// The library's applet folders, sorted by their entry's name.
  public static func libraryFolders() -> [URL] {
    AppletSources.folders(in: library).map { $0.appending(path: "applet", directoryHint: .isDirectory).standardizedFileURL }.filter(LocalArtifact.isApplet)
  }

  /// Whether `folder` is inside ``library``.
  nonisolated public static func isInLibrary(_ folder: URL) -> Bool { folder.standardizedFileURL.path.hasPrefix(library.standardizedFileURL.path + "/") }

  /// Loads the registered folders from user defaults, dropping any in the library or without a manifest, and indexes them with the
  /// library's applets.
  public init() {
    let paths = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
    let folders = paths.map { LocalArtifact.canonicalFolder(URL(filePath: $0, directoryHint: .isDirectory)) }.filter {
      !Self.isInLibrary($0) && FileManager.default.fileExists(atPath: LocalArtifact.manifestFile(in: $0).path)
    }

    registered = Set(folders.map(\.path))

    for folder in folders + Self.libraryFolders() { byId[LocalArtifact.id(for: folder)] = folder }

    if registered != Set(paths) { saveRegistered() }
  }
}
