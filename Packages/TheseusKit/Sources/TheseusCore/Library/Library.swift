import Foundation
import TheseusStorage

/// The library item folders opened so far, kept across launches so an `artifact://` or `mount://` address finds its folder
/// again, and the applet library every project sees.
@MainActor
public final class Library {
  private let defaultsKey = "localArtifactFolders"

  /// The applets that belong to the user rather than one project, each in `<id>/applet/`. Theseus keeps its records of library items and
  /// applets here too, outside every project.
  nonisolated public static let appletLibrary = AppPaths.support.appending(path: "Applets", directoryHint: .isDirectory)

  private var registered: Set<String> = []
  private var byId: [String: URL] = [:]

  /// Registers a folder as an applet or a web artifact, writing its manifest when it has none.
  public func open(_ folder: URL, applet: Bool) throws -> Library.Item {
    register(try Library.Item.adopt(Library.Item.canonicalFolder(folder), applet: applet))
  }

  /// Registers an existing item without writing its manifest.
  @discardableResult
  public func register(_ folder: URL) throws -> Library.Item {
    register(try Library.Item.read(Library.Item.canonicalFolder(folder)))
  }

  private func register(_ item: Library.Item) -> Library.Item {
    let folder = item.folder
    byId[item.id] = folder

    if !Self.isInAppletLibrary(folder), registered.insert(folder.path).inserted { saveRegistered() }

    return item
  }

  /// The folder an address's item id names: a registered one, or one in the applet library.
  public func folder(id: String) -> URL? { byId[id] }

  /// Drops a folder from the registered items, so its address no longer finds it.
  public func forget(_ folder: URL) {
    byId[Library.Item.id(for: folder)] = nil

    if registered.remove(Library.Item.canonicalFolder(folder).path) != nil { saveRegistered() }
  }

  private func saveRegistered() { UserDefaults.standard.set(registered.sorted(), forKey: defaultsKey) }

  /// The applet library's folders, sorted by their entry's name.
  public static func appletLibraryFolders() -> [URL] {
    AppletSources.folders(in: appletLibrary).map { $0.appending(path: "applet", directoryHint: .isDirectory).standardizedFileURL }.filter(Library.Item.isApplet)
  }

  /// Whether `folder` is inside ``appletLibrary``.
  nonisolated public static func isInAppletLibrary(_ folder: URL) -> Bool { folder.standardizedFileURL.path.hasPrefix(appletLibrary.standardizedFileURL.path + "/") }

  /// Loads the registered folders from user defaults, dropping any in the applet library or without a manifest, and indexes them with the
  /// applet library's applets.
  public init() {
    let paths = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
    let folders = paths.map { Library.Item.canonicalFolder(URL(filePath: $0, directoryHint: .isDirectory)) }.filter {
      !Self.isInAppletLibrary($0) && FileManager.default.fileExists(atPath: Library.Item.manifestFile(in: $0).path)
    }

    registered = Set(folders.map(\.path))

    for folder in folders + Self.appletLibraryFolders() { byId[Library.Item.id(for: folder)] = folder }

    if registered != Set(paths) { saveRegistered() }
  }
}
