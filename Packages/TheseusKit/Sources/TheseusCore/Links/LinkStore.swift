import Foundation

/// Each project's pinned files, artifacts, triggers, servers and tasks, in the order pinned, in `pins.json`, and the app-wide bookmarks
/// in the order added, in `bookmarks.json`, both beside the workspace's records. Pins are shared by every window on the project.
/// Conversation pins stay on the session records. Reading pins or bookmarks inside `keepCurrent` follows their changes. A move found
/// while reading is saved without telling observers, since the reader already has the new place.
@MainActor @Observable
public final class LinkStore {
  private let pinsFile: URL
  private let bookmarksFile: URL
  @ObservationIgnored private var storedPins: [String: [ItemLink]] = [:]
  @ObservationIgnored private var storedBookmarks: [ItemLink] = []
  /// Files that exist but could not be read. Saving over one would lose every entry it holds, so each save to it throws this error.
  @ObservationIgnored private var readErrors: [URL: any Error] = [:]

  public var bookmarks: [ItemLink] {
    access(keyPath: \.bookmarks)
    return storedBookmarks
  }

  public init(directory: URL) {
    pinsFile = directory.appending(path: "pins.json")
    bookmarksFile = directory.appending(path: "bookmarks.json")
    storedPins = read(pinsFile) ?? [:]
    storedBookmarks = read(bookmarksFile) ?? []
  }

  private func read<Value: Decodable>(_ file: URL) -> Value? {
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }

    do {
      return try JSONDecoder().decode(Value.self, from: Data(contentsOf: file))
    } catch {
      log.error("Could not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      readErrors[file] = error
      return nil
    }
  }

  // MARK: Pins

  /// A project's pins in order, a file-backed one at where its thing is now. One whose thing is missing is left out but kept, so it
  /// lists again when the thing comes back.
  public func pins(in project: URL) -> [ItemLink] {
    access(keyPath: \.storedPins)
    let key = project.standardizedFileURL.path
    var links = storedPins[key] ?? []
    let paths = Self.locate(&links)

    if links != storedPins[key] ?? [] {
      storedPins[key] = links
      quietlySave(storedPins, to: pinsFile)
    }

    return links.indices.filter { paths[$0] != nil }.map { links[$0] }
  }

  public func isPinned(_ link: ItemLink) -> Bool {
    access(keyPath: \.storedPins)
    return storedPins[link.project]?.contains { $0.id == link.id } == true
  }

  /// Pins every link, or unpins them all when each is pinned already. The change is kept only once it is saved.
  public func togglePin(_ links: [ItemLink]) throws {
    guard !links.isEmpty else { return }

    let pinning = !links.allSatisfy(isPinned)
    var proposed = storedPins

    for link in links {
      var listed = proposed[link.project] ?? []

      if pinning, !listed.contains(where: { $0.id == link.id }) { listed.append(link) }

      if !pinning { listed.removeAll { $0.id == link.id } }

      proposed[link.project] = listed.isEmpty ? nil : listed
    }

    try save(proposed, to: pinsFile)
    withMutation(keyPath: \.storedPins) { storedPins = proposed }
  }

  // MARK: Bookmarks

  /// Every bookmark in order, each file-backed one at where its thing is now, with that path, or nil when its thing is missing.
  public func locatedBookmarks() -> [(link: ItemLink, path: String?)] {
    var links = bookmarks
    let paths = Self.locate(&links)

    if links != storedBookmarks {
      storedBookmarks = links
      quietlySave(links, to: bookmarksFile)
    }

    return Array(zip(links, paths))
  }

  public func isBookmarked(_ link: ItemLink) -> Bool { bookmarks.contains { $0.id == link.id } }

  /// Whether the thing a list row shows is bookmarked, without making its link, which reads a file's bookmark data.
  public func isBookmarked(_ kind: ItemLink.Kind, project: URL, key: String) -> Bool {
    let project = project.standardizedFileURL.path
    let key = kind == .file || kind == .artifact || kind == .trigger ? URL(filePath: key).standardizedFileURL.path : key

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
    try save(proposed, to: bookmarksFile)
    withMutation(keyPath: \.bookmarks) { storedBookmarks = proposed }
  }

  // MARK: Storage

  /// Moves each file-backed link to where its thing is now and returns those paths, nil for a missing thing. A move onto a path that
  /// another link in the list has already keeps the two apart.
  private static func locate(_ links: inout [ItemLink]) -> [String?] {
    var paths: [String?] = []

    for index in links.indices {
      let (path, updated) = links[index].locate()

      if let updated, !links.indices.contains(where: { $0 != index && links[$0].id == updated.id }) { links[index] = updated }

      paths.append(path)
    }

    return paths
  }

  private func quietlySave(_ value: some Encodable, to file: URL) {
    do {
      try save(value, to: file)
    } catch {
      log.error("Could not save \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  private func save(_ value: some Encodable, to file: URL) throws {
    if let error = readErrors[file] { throw error }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try encoder.encode(value).write(to: file, options: .atomic)
  }
}
