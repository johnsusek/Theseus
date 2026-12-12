import Foundation

/// The artifact folders opened so far, kept across launches so an `artifact://` address finds its folder again.
@MainActor
public final class LocalArtifacts {
  private let defaultsKey = "localArtifactFolders"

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

  /// The registered folder an address's host names.
  public func folder(id: String) -> URL? { registered.first { LocalArtifact.id(for: $0) == id } }

  public var registered: [URL] { folders.map { URL(filePath: $0, directoryHint: .isDirectory) } }

  public init() {}
}
