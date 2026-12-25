import Foundation

/// A thing in a project that can be bookmarked: a conversation, a file or folder, a library item, a trigger, a launch.json server, a
/// tasks.json task, a web page or a slash command; or a Viewer tab, which is only pinned in the Viewer's strip.
public struct ItemLink: Codable, Equatable, Sendable {
  /// The sort of thing a link points to.
  public enum Kind: String, Codable, Sendable { case conversation, file, libraryItem = "artifact", trigger, server, task, page, tab, command }

  /// The sort of thing this link points to.
  public var kind: Kind
  /// The project folder's path.
  public var project: String
  /// A conversation's session id; the absolute path of a file, a library item's folder or a trigger file; the name of a server or task;
  /// a page's address; a tab's address or file path; a command's full name, such as `typesafe:typesafe-ai`.
  public var key: String
  /// The thing's name when the link was made, shown where the thing itself can't be read.
  public var title: String
  /// For a file, library item or trigger: URL bookmark data, so the link follows a move or rename.
  public var fileBookmark: Data?

  /// Two links are the same link when their ids match.
  public var id: String { "\(kind.rawValue)|\(project)|\(key)" }
  /// Whether the link points to something on disk (a file, library item or trigger) and carries bookmark data.
  public var isFileBacked: Bool { kind == .file || kind == .libraryItem || kind == .trigger }

  /// Makes a link with standardized paths. A file-backed link also records bookmark data for `key`, which reads the file system.
  public init(_ kind: Kind, project: URL, key: String, title: String) {
    self.kind = kind
    self.project = project.standardizedFileURL.path
    self.key = key
    self.title = title
    guard isFileBacked else { return }

    self.key = URL(filePath: key).standardizedFileURL.path
    fileBookmark = Self.bookmark(self.key)
  }

  /// A file's link, titled with its name.
  public static func file(_ url: URL, project: URL) -> ItemLink { ItemLink(.file, project: project, key: url.path, title: url.lastPathComponent) }

  /// A library item folder's link with the given title.
  public static func libraryItem(_ folder: URL, project: URL, title: String) -> ItemLink { ItemLink(.libraryItem, project: project, key: folder.path, title: title) }

  /// A slash command's link, keyed by its full name and titled with the name after its last colon.
  public static func command(_ skill: Skill, project: URL) -> ItemLink { ItemLink(.command, project: project, key: skill.name, title: skill.title) }

  private static func bookmark(_ path: String) -> Data? {
    do {
      return try URL(filePath: path).bookmarkData()
    } catch {
      log.debug("No bookmark for \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Whether `path` is inside a Trash folder, where bookmark data follows a trashed file.
  static func isTrashed(_ path: String) -> Bool { path.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" } }

  /// Where a file-backed link's thing is now, and the link to keep when that moved or its bookmark data went stale. The bookmark's
  /// path wins; when it doesn't resolve, or resolves into the Trash, the stored path stands, so a file a branch switch removed is found
  /// again when it comes back. Nil when nothing is at that path or it is in the Trash.
  public func locate() -> (path: String?, updated: ItemLink?) {
    guard isFileBacked else { return (key, nil) }

    if let fileBookmark {
      var isStale = false

      do {
        let path = try URL(resolvingBookmarkData: fileBookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale).standardizedFileURL.path

        if !Self.isTrashed(path), FileManager.default.fileExists(atPath: path) {
          // Bookmark data resolves to the real path, so a key through a symlink only moved when the real paths differ.
          let isSame = URL(filePath: path).resolvingSymlinksInPath().path == URL(filePath: key).resolvingSymlinksInPath().path
          var updated = self

          guard !isSame else {
            guard isStale else { return (key, nil) }

            updated.fileBookmark = Self.bookmark(key)
            return (key, updated)
          }

          updated.key = path
          updated.fileBookmark = Self.bookmark(path)
          return (path, updated)
        }
      } catch {
        log.debug("Bookmark for \(key, privacy: .public) did not resolve: \(error.localizedDescription, privacy: .public)")
      }
    }

    guard !Self.isTrashed(key), FileManager.default.fileExists(atPath: key) else { return (nil, nil) }

    return (key, nil)
  }

  /// Moves each file-backed link to where its thing is now and returns those paths, nil for a missing thing. A move onto a path that
  /// another link in the list has already keeps the two apart.
  static func locate(_ links: inout [ItemLink]) -> [String?] {
    var paths: [String?] = []

    for index in links.indices {
      let (path, updated) = links[index].locate()

      if let updated, !links.indices.contains(where: { $0 != index && links[$0].id == updated.id }) { links[index] = updated }

      paths.append(path)
    }

    return paths
  }
}

/// Splits `items` into the bookmarked ones, in the order `bookmarked` lists their keys, and the rest in their own order.
public func bookmarkedFirst<Item>(_ items: [Item], bookmarked: [String], key: (Item) -> String) -> (bookmarked: [Item], rest: [Item]) {
  let keys = Set(bookmarked)
  let found = Dictionary(items.map { (key($0), $0) }) { first, _ in first }

  return (bookmarked.compactMap { found[$0] }, items.filter { !keys.contains(key($0)) })
}

/// The Bookmarks menu's sections: one per project with bookmarks, `front` first and the rest by folder name, each in bookmark order.
public func bookmarkSections(_ links: [ItemLink], front: String?) -> [(project: String, links: [ItemLink])] {
  let grouped = Dictionary(grouping: links, by: \.project)
  let name = { (path: String) in URL(filePath: path).lastPathComponent.localizedLowercase }
  let order = grouped.keys.sorted { ($0 == front ? 0 : 1, name($0), $0) < ($1 == front ? 0 : 1, name($1), $1) }

  return order.map { ($0, grouped[$0] ?? []) }
}
