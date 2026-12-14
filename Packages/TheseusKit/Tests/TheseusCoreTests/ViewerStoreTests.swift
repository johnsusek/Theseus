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
    #expect(reloaded["first"]?.isShown == nil)
    #expect(reloaded["first"]?.tabs == [tab])
    reloaded.setShown(true, for: "first")
    #expect(reloaded["first"]?.isShown == true)
    await reloaded.flush()

    let shown = ViewerStore(directory: folder)
    #expect(shown["first"] == ViewerState(opened: [tab], tabs: [tab], selection: tab.id, isShown: true))
    #expect(shown["second"]?.isShown == nil)
    shown.setShown(false, for: "first")
    await shown.flush()

    #expect(ViewerStore(directory: folder)["first"]?.isShown == false)
  }
}
