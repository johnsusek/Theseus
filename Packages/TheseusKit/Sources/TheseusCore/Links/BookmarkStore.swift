import Foundation
import TheseusStorage

/// The app-wide bookmarks in the order added, in `bookmarks.json` beside the workspace's records. Reading them inside `keepCurrent`
/// follows their changes. A move found while reading is saved without telling observers, since the reader already has the new place.
@MainActor @Observable
public final class BookmarkStore {
  @ObservationIgnored private var stored: StoredValue<[ItemLink]>

  /// Every bookmark in the order added, as stored.
  public var bookmarks: [ItemLink] {
    access(keyPath: \.bookmarks)
    return stored.value
  }

  /// Reads the bookmarks from `bookmarks.json` in `directory`.
  public init(directory: URL) { stored = StoredValue(StoreFile(directory.appending(path: "bookmarks.json")), default: []) }

  /// Every bookmark in order, each file-backed one at where its thing is now, with that path, or nil when its thing is missing.
  public func locatedBookmarks() -> [(link: ItemLink, path: String?)] {
    var links = bookmarks
    let paths = ItemLink.locate(&links)

    if links != stored.value {
      stored.value = links

      do {
        try stored.save()
      } catch {
        log.error("Could not save \(self.stored.file.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }

    return Array(zip(links, paths))
  }

  /// The bookmarks of `project` whose things are there, in order, each file-backed one at where its thing is now.
  public func bookmarks(in project: URL) -> [ItemLink] {
    let project = project.standardizedFileURL.path

    return locatedBookmarks().compactMap { $0.link.project == project && $0.path != nil ? $0.link : nil }
  }

  /// Whether a bookmark with the same id as `link` exists.
  public func isBookmarked(_ link: ItemLink) -> Bool { bookmarks.contains { $0.id == link.id } }

  /// Whether the thing a list row shows is bookmarked, without making its link, which reads a file's bookmark data.
  public func isBookmarked(_ kind: ItemLink.Kind, project: URL, key: String) -> Bool {
    let project = project.standardizedFileURL.path
    let key = kind == .file || kind == .libraryItem || kind == .trigger ? URL(filePath: key).standardizedFileURL.path : key

    return bookmarks.contains { $0.kind == kind && $0.project == project && $0.key == key }
  }

  /// Bookmarks every link, or removes them all when each is bookmarked already.
  public func toggleBookmark(_ links: [ItemLink]) throws {
    guard !links.isEmpty else { return }

    guard links.allSatisfy(isBookmarked) else {
      let ids = Set(bookmarks.map(\.id))
      var added = bookmarks

      for link in links where !ids.contains(link.id) && !added.contains(where: { $0.id == link.id }) { added.append(link) }

      return try setBookmarks(added)
    }

    let ids = Set(links.map(\.id))
    try setBookmarks(bookmarks.filter { !ids.contains($0.id) })
  }

  /// Removes the bookmark with the same id as `link` and saves.
  public func removeBookmark(_ link: ItemLink) throws { try setBookmarks(bookmarks.filter { $0.id != link.id }) }

  /// Moves the bookmarks at `offsets` to before the bookmark at `destination`, as a list's drag does.
  public func moveBookmarks(fromOffsets offsets: IndexSet, toOffset destination: Int) throws {
    let moving = offsets.filter(bookmarks.indices.contains).map { bookmarks[$0] }
    var rest = bookmarks.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
    let insertion = destination - offsets.filter { $0 < destination }.count
    rest.insert(contentsOf: moving, at: min(max(insertion, 0), rest.count))
    try setBookmarks(rest)
  }

  private func setBookmarks(_ proposed: [ItemLink]) throws {
    try withMutation(keyPath: \.bookmarks) { try stored.save(proposed) }
  }
}
