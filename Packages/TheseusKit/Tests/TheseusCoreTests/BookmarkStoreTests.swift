import Foundation
import Testing
import TheseusCore

@MainActor
struct BookmarkStoreTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
  var project: URL { folder.appending(path: "project") }
  var other: URL { folder.appending(path: "other") }

  func makeFile(_ name: String) throws -> URL {
    let url = project.appending(path: name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: url)
    return url
  }

  func cleanUp() {
    #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) }
  }

  @Test func togglesAndMovesBookmarks() throws {
    defer { cleanUp() }

    let store = BookmarkStore(directory: folder)
    let chat = ItemLink(.conversation, project: project, key: "abc", title: "Chat")
    let page = ItemLink(.page, project: other, key: "https://example.com", title: "Example")
    let server = ItemLink(.server, project: project, key: "dev", title: "dev")

    try store.toggleBookmark([chat])
    try store.toggleBookmark([page, server])
    #expect(store.bookmarks.map(\.id) == [chat.id, page.id, server.id])

    try store.moveBookmarks(fromOffsets: [2], toOffset: 0)
    #expect(store.bookmarks.map(\.id) == [server.id, chat.id, page.id])
    try store.moveBookmarks(fromOffsets: [0], toOffset: 3)
    #expect(store.bookmarks.map(\.id) == [chat.id, page.id, server.id])

    // A mixed selection adds the rest; an all-bookmarked one removes.
    try store.toggleBookmark([chat, page])
    #expect(store.bookmarks.map(\.id) == [server.id])
    try store.removeBookmark(server)
    #expect(store.bookmarks.isEmpty)
  }

  @Test func bookmarksRoundTripAndFollowAMove() throws {
    defer { cleanUp() }

    let file = try makeFile("old.md")
    let renamed = project.appending(path: "new.md")
    let deleted = try makeFile("gone.md")
    let store = BookmarkStore(directory: folder)
    try store.toggleBookmark([.file(file, project: project), .file(deleted, project: project)])
    try FileManager.default.moveItem(at: file, to: renamed)
    try FileManager.default.removeItem(at: deleted)

    let located = BookmarkStore(directory: folder).locatedBookmarks()
    #expect(located.map(\.path) == [renamed.path, nil])
    #expect(BookmarkStore(directory: folder).bookmarks.map(\.key) == [renamed.path, deleted.path])
  }

  @Test func leavesAnUnreadableFileAlone() throws {
    defer { cleanUp() }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "bookmarks.json")
    try Data("[broken".utf8).write(to: file)
    let store = BookmarkStore(directory: folder)
    let link = ItemLink(.server, project: project, key: "dev", title: "dev")

    #expect(throws: (any Error).self) { try store.toggleBookmark([link]) }
    #expect(!store.isBookmarked(link))
    #expect(try String(contentsOf: file, encoding: .utf8) == "[broken")
  }

  @Test func sectionsBookmarksFrontProjectFirst() {
    let link = { (project: String, key: String) in ItemLink(.task, project: URL(filePath: project), key: key, title: key) }
    let links = [link("/a/Zeta", "1"), link("/b/alpha", "2"), link("/c/Mid", "3"), link("/a/Zeta", "4")]

    let sections = bookmarkSections(links, front: "/c/Mid")
    #expect(sections.map(\.project) == ["/c/Mid", "/b/alpha", "/a/Zeta"])
    #expect(sections.last?.links.map(\.key) == ["1", "4"])
    #expect(bookmarkSections(links, front: "/elsewhere").map(\.project) == ["/b/alpha", "/c/Mid", "/a/Zeta"])
    #expect(bookmarkSections([], front: nil).isEmpty)
  }

  @Test func listsPinnedFirstInPinOrder() {
    let split = pinnedFirst(["a", "b", "c", "d"], pinned: ["c", "x", "a"]) { $0 }
    #expect(split.pinned == ["c", "a"])
    #expect(split.rest == ["b", "d"])

    let unpinned = pinnedFirst(["a", "b"], pinned: []) { $0 }
    #expect(unpinned.pinned.isEmpty)
    #expect(unpinned.rest == ["a", "b"])
  }
}
