import Foundation
import Testing
import TheseusCore

@MainActor
struct ViewerStoreTests {
  @Test func flushPersistsConversationAddressesAndProjectPins() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let project = folder.appending(path: "project")
    let pin = ViewerEntry(id: "docs", address: "https://example.com")
    let tab = ViewerEntry(id: pin.id, address: "https://example.com/help")
    let store = ViewerStore(directory: folder)
    let other = ViewerEntry(id: "other", address: "https://example.org")
    store.pin(pin, in: project)
    store.pin(other, in: project)
    store.pin(tab, in: project)
    store.movePin(other.id, to: 0, in: project)
    store["session"] = ViewerState(places: [tab], selection: tab.id)
    #expect(store.pinned(in: project) == [other, pin])
    await store.flush()

    let reloaded = ViewerStore(directory: folder)
    #expect(reloaded.pinned(in: project) == [other, pin])
    #expect(reloaded["session"]?.places == [tab])
    reloaded.unpin(pin.id, in: project)
    #expect(reloaded.pinned(in: project) == [other])
    #expect(reloaded["session"]?.places == [tab])
    await reloaded.flush()
  }

  @Test func persistsVisibilityWithoutReplacingTabs() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let tab = ViewerEntry(id: "docs", address: "https://example.com")
    let store = ViewerStore(directory: folder)
    store["first"] = ViewerState(opened: [tab], tabs: [tab], selection: tab.id)
    store["second"] = ViewerState(tabs: [tab])

    #expect(store["first"]?.selection == tab.id)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    await store.flush()

    let reloaded = ViewerStore(directory: folder)
    #expect(reloaded["first"] == ViewerState(opened: [tab], tabs: [tab], selection: tab.id))
    #expect(reloaded["second"]?.tabs == [tab])
  }

  @Test(arguments: ["viewer-tabs.json", "viewer-pins.json"])
  func damagedStateBlocksOnlyItsOwnWrites(_ name: String) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let firstProject = folder.appending(path: "firstProject")
    let secondProject = folder.appending(path: "secondProject")
    let entry = ViewerEntry(id: "docs", address: "https://example.com")
    let state = ViewerState(tabs: [entry])
    let store = ViewerStore(directory: folder)
    store["first"] = state
    store.pin(entry, in: firstProject)
    await store.flush()

    let file = folder.appending(path: name)
    let valid = try Data(contentsOf: file)
    let damaged = valid + Data([0xFF])
    try damaged.write(to: file)

    let reopened = ViewerStore(directory: folder)
    #expect(reopened.readErrors[file] != nil)
    reopened["second"] = state
    reopened.pin(entry, in: secondProject)
    await reopened.flush()
    #expect(try Data(contentsOf: file) == damaged)
    #expect((reopened["second"] != nil) == (name == "viewer-pins.json"))
    #expect((!reopened.pinned(in: secondProject).isEmpty) == (name == "viewer-tabs.json"))

    try valid.write(to: file)
    reopened.reloadUnreadableFiles()
    #expect(reopened.readErrors.isEmpty)
    reopened["second"] = state
    reopened.pin(entry, in: secondProject)
    await reopened.flush()

    let repaired = ViewerStore(directory: folder)
    #expect(repaired["first"] == state)
    #expect(repaired["second"] == state)
    #expect(repaired.pinned(in: firstProject) == [entry])
    #expect(repaired.pinned(in: secondProject) == [entry])
  }
}
