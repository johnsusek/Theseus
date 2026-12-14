import Foundation
import Testing
import TheseusCore

@MainActor
struct ViewerStoreTests {
  @Test func persistsVisibilityWithoutReplacingTabs() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    let tab = ViewerEntry(id: "docs", address: "https://example.com")
    let store = ViewerStore(directory: folder)
    store["first"] = ViewerState(opened: [tab], tabs: [tab], selection: tab.id)
    store["second"] = ViewerState(tabs: [tab])

    let reloaded = ViewerStore(directory: folder)
    #expect(reloaded["first"]?.isShown == nil)
    #expect(reloaded["first"]?.tabs == [tab])
    reloaded.setShown(true, for: "first")

    let shown = ViewerStore(directory: folder)
    #expect(shown["first"] == ViewerState(opened: [tab], tabs: [tab], selection: tab.id, isShown: true))
    #expect(shown["second"]?.isShown == nil)
    shown.setShown(false, for: "first")

    #expect(ViewerStore(directory: folder)["first"]?.isShown == false)
  }
}
