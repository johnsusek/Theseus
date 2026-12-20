import Foundation
import TheseusStorage

/// The artifact folders opened so far, kept across launches so an `artifact://` or `mount://` address finds its folder again, and the
/// library of artifacts every project sees.
@MainActor
public final class LocalArtifacts {
  private let defaultsKey = "localArtifactFolders"

  /// The artifacts that belong to the user rather than one project, each in `<id>/app/`. Theseus keeps its records of artifacts here
  /// too, outside every project.
  nonisolated public static let library = AppPaths.support.appending(path: "Apps", directoryHint: .isDirectory)

  private var registered: Set<String> = []
  private var byId: [String: URL] = [:]

  /// Registers a folder, writing its manifest when it has none.
  public func open(_ folder: URL) throws -> LocalArtifact {
    register(try LocalArtifact.adopt(LocalArtifact.canonicalFolder(folder)))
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

  public func forget(_ folder: URL) {
    byId[LocalArtifact.id(for: folder)] = nil

    if registered.remove(LocalArtifact.canonicalFolder(folder).path) != nil { saveRegistered() }
  }

  private func saveRegistered() { UserDefaults.standard.set(registered.sorted(), forKey: defaultsKey) }

  /// The library's artifact folders, sorted by their entry's name.
  public static func libraryFolders() -> [URL] {
    ExtensionSources.folders(in: library).map { $0.appending(path: "app", directoryHint: .isDirectory).standardizedFileURL }.filter { FileManager.default.fileExists(atPath: LocalArtifact.manifestFile(in: $0).path) }
  }

  nonisolated public static func isInLibrary(_ folder: URL) -> Bool { folder.standardizedFileURL.path.hasPrefix(library.standardizedFileURL.path + "/") }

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
