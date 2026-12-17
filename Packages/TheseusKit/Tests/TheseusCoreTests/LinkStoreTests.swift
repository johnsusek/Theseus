import Foundation
import Testing
@testable import TheseusCore

@MainActor
struct LinkStoreTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
  var project: URL { folder.appending(path: "project") }
  var other: URL { folder.appending(path: "other") }

  func makeFile(_ name: String, in parent: URL? = nil) throws -> URL {
    let url = (parent ?? project).appending(path: name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: url)
    return url
  }

  func cleanUp() {
    #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) }
  }

  @Test func togglesInOrderPerProject() throws {
    defer { cleanUp() }

    let store = LinkStore(directory: folder)
    let first = ItemLink(.server, project: project, key: "dev", title: "dev")
    let second = ItemLink(.task, project: project, key: "test", title: "test")
    let elsewhere = ItemLink(.server, project: other, key: "dev", title: "dev")

    try store.togglePin([second])
    try store.togglePin([first])
    try store.togglePin([elsewhere])
    #expect(store.pins(in: project).map(\.id) == [second.id, first.id])
    #expect(store.pins(in: other).map(\.id) == [elsewhere.id])

    // A mixed selection pins the rest; an all-pinned one unpins.
    try store.togglePin([first])
    try store.togglePin([first, second])
    #expect(store.pins(in: project).map(\.id) == [second.id, first.id])
    try store.togglePin([first, second])
    #expect(store.pins(in: project).isEmpty)
    #expect(store.isPinned(elsewhere))
  }

  @Test func roundTripsThroughItsFile() throws {
    defer { cleanUp() }

    let file = try makeFile("notes.md")
    let store = LinkStore(directory: folder)
    try store.togglePin([.file(file, project: project), ItemLink(.task, project: project, key: "build", title: "build")])

    let reloaded = LinkStore(directory: folder)
    #expect(reloaded.pins(in: project).map(\.key) == [file.path, "build"])
  }

  @Test func followsARenamedFile() throws {
    defer { cleanUp() }

    let file = try makeFile("old.md")
    let renamed = project.appending(path: "new.md")
    let store = LinkStore(directory: folder)
    try store.togglePin([.file(file, project: project)])
    try FileManager.default.moveItem(at: file, to: renamed)

    #expect(store.pins(in: project).map(\.key) == [renamed.path])
    #expect(LinkStore(directory: folder).pins(in: project).map(\.key) == [renamed.path])
  }

  @Test func leavesOutTrashedAndDeletedFilesUntilTheyReturn() throws {
    defer { cleanUp() }

    let trashed = try makeFile("trashed.md")
    let deleted = try makeFile("deleted.md")
    let store = LinkStore(directory: folder)
    try store.togglePin([.file(trashed, project: project), .file(deleted, project: project)])

    try FileManager.default.createDirectory(at: folder.appending(path: ".Trash"), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: trashed, to: folder.appending(path: ".Trash/trashed.md"))
    try FileManager.default.removeItem(at: deleted)
    #expect(store.pins(in: project).isEmpty)

    try Data("back".utf8).write(to: deleted)
    #expect(store.pins(in: project).map(\.key) == [deleted.path])
    #expect(ItemLink.isTrashed(folder.appending(path: ".Trash/trashed.md").path))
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
