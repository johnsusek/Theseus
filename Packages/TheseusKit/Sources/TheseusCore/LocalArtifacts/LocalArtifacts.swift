import Foundation

/// The artifact folders opened so far, kept across launches so an `artifact://` or `mount://` address finds its folder again, and the
/// library of artifacts every project sees.
@MainActor
public final class LocalArtifacts {
  private let defaultsKey = "localArtifactFolders"

  /// The artifacts that belong to the user rather than one project, each in `<id>/app/`. Theseus keeps its records of artifacts here
  /// too, outside every project.
  nonisolated public static let library = URL.applicationSupportDirectory.appending(path: "Theseus/Apps", directoryHint: .isDirectory)

  private var folders: [String] {
    get { UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [] }
    set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
  }

  /// Registers a folder, writing its manifest when it has none.
  public func open(_ folder: URL) throws -> LocalArtifact {
    let folder = folder.standardizedFileURL
    let artifact = try LocalArtifact.adopt(folder)

    if !folders.contains(folder.path) { folders.append(folder.path) }

    return artifact
  }

  /// The folder an address's artifact id names: a registered one, or one in the library.
  public func folder(id: String) -> URL? { (registered + Self.libraryFolders()).first { LocalArtifact.id(for: $0) == id } }

  public var registered: [URL] { folders.map { URL(filePath: $0, directoryHint: .isDirectory) } }

  /// The library's artifact folders, sorted by their entry's name.
  public static func libraryFolders() -> [URL] {
    ExtensionSources.folders(in: library).map { $0.appending(path: "app", directoryHint: .isDirectory).standardizedFileURL }.filter { FileManager.default.fileExists(atPath: LocalArtifact.manifestFile(in: $0).path) }
  }

  public static func isInLibrary(_ folder: URL) -> Bool { folder.standardizedFileURL.path.hasPrefix(library.standardizedFileURL.path + "/") }

  public init() {}
}
