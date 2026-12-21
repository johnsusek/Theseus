import Foundation
import Testing
import TheseusCore

@MainActor
struct ViewerStoreTests {
  @Test func persistsVisibilityWithoutReplacingTabs() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let tab = ViewerEntry(id: "docs", address: "https://example.com")
    let place = ViewerEntry(id: tab.id, address: "https://example.com/help")
    let store = ViewerStore(directory: folder)
    store["first"] = ViewerState(opened: [tab], tabs: [tab], selection: tab.id)
    store["second"] = ViewerState(tabs: [tab], places: [place])

    #expect(store["first"]?.selection == tab.id)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    await store.flush()

    let reloaded = ViewerStore(directory: folder)
    #expect(reloaded["first"] == ViewerState(opened: [tab], tabs: [tab], selection: tab.id))
    #expect(reloaded["second"] == ViewerState(tabs: [tab], places: [place]))
  }

  @Test func damagedStateBlocksWritesUntilItReads() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let entry = ViewerEntry(id: "docs", address: "https://example.com")
    let state = ViewerState(tabs: [entry])
    let store = ViewerStore(directory: folder)
    store["first"] = state
    await store.flush()

    let file = folder.appending(path: "viewer-tabs.json")
    let valid = try Data(contentsOf: file)
    let damaged = valid + Data([0xFF])
    try damaged.write(to: file)

    let reopened = ViewerStore(directory: folder)
    #expect(reopened.readError != nil)
    #expect(reopened.url == file)
    reopened["second"] = state
    await reopened.flush()
    #expect(try Data(contentsOf: file) == damaged)
    #expect(reopened["second"] == nil)

    try valid.write(to: file)
    reopened.reloadIfUnreadable()
    #expect(reopened.readError == nil)
    reopened["second"] = state
    await reopened.flush()

    let repaired = ViewerStore(directory: folder)
    #expect(repaired["first"] == state)
    #expect(repaired["second"] == state)
  }
}
