import Foundation
import Testing
import TheseusCore

@MainActor
struct ViewerSessionTests {
  private let project = URL(filePath: "/work/app", directoryHint: .isDirectory)
  private let docs = ViewerEntry(id: "page:example.com", address: "https://example.com/", title: "Docs")
  private let blog = ViewerEntry(id: "page:example.org", address: "https://example.org/", title: "Blog")
  private let pane = ViewerEntry(id: "page:mod", address: "mod://plugin/pane", title: "Pane")

  /// Runs `body` on a store in a new folder, which goes once the store's writes have finished.
  private func withStore(_ body: (ViewerStore, ViewerSession, URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let store = ViewerStore(directory: folder)

    try await body(store, ViewerSession(store: store, project: project), folder)
    await store.flush()

    if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
  }

  @Test func savingWritesTheTabsSelectionAndMovedPinPlaces() async throws {
    try await withStore { store, session, folder in
      let moved = ViewerEntry(id: blog.id, address: "https://example.org/post", title: "Post")
      session.pin(blog)
      #expect(session.adopt("first", unpinned: [ViewerSession.homeId]) == nil)
      session.history.keep(docs, in: nil, folder: project)
      session.history.setPlace(moved)

      let items = [docs.id: docs, blog.id: moved]
      session.save(tabs: [blog.id, ViewerSession.homeId, docs.id, "blank"], selection: docs.id) { id in items[id] ?? ViewerEntry(id: id, address: "") }
      await store.flush()

      let saved = ViewerStore(directory: folder)["first"]
      #expect(saved == ViewerState(opened: [docs], tabs: [ViewerEntry(id: ViewerSession.homeId, address: ""), docs], places: [moved], selection: docs.id))
    }
  }

  @Test func savingBeforeASessionWritesNothing() async throws {
    try await withStore { store, session, _ in
      session.save(tabs: [docs.id], selection: docs.id) { _ in docs }

      #expect(store.tabsRevision == 0)
    }
  }

  @Test func adoptingRestoresTheSavedTabsSelectionAndPlaces() async throws {
    try await withStore { store, session, _ in
      let place = ViewerEntry(id: blog.id, address: "https://example.org/post", title: "Post")
      let state = ViewerState(opened: [docs], tabs: [ViewerEntry(id: ViewerSession.homeId, address: ""), docs], places: [place], selection: docs.id)
      store["saved"] = state

      #expect(session.adopt("saved", unpinned: [ViewerSession.homeId]) == state)
      #expect(session.id == "saved")
      #expect(session.history.opened == [docs])
      #expect(session.history.place(for: docs.id) == docs)
      #expect(session.history.place(for: blog.id) == place)
      #expect(session.history.place(for: ViewerSession.homeId) == nil)
    }
  }

  @Test func adoptingKeepsTheTabsOpenAndDropsThePreviousSession() async throws {
    try await withStore { store, session, _ in
      store["next"] = ViewerState(opened: [blog], tabs: [blog], selection: blog.id)
      _ = session.adopt("first", unpinned: [])
      session.history.keep(docs, in: nil, folder: project)
      session.save(tabs: [docs.id], selection: docs.id) { _ in docs }
      #expect(store["first"]?.tabs == [docs])

      #expect(session.adopt("next", unpinned: [docs.id]) == nil)
      #expect(store["first"] == nil)
      #expect(session.history.opened == [blog, docs])
      #expect(session.history.place(for: blog.id) == nil)
    }
  }

  @Test func forgettingDropsBothSessions() async throws {
    try await withStore { store, session, _ in
      store["started"] = ViewerState(tabs: [blog])
      _ = session.adopt("first", unpinned: [])
      session.save(tabs: [ViewerSession.homeId], selection: nil) { _ in nil }

      session.forget(also: "started")

      #expect(store["first"] == nil)
      #expect(store["started"] == nil)
    }
  }

  @Test func otherSessionsListTheirTabsOnce() async throws {
    try await withStore { store, session, _ in
      store["a"] = ViewerState(tabs: [ViewerEntry(id: ViewerSession.homeId, address: ""), docs, ViewerEntry(id: "blank", address: "")])
      store["b"] = ViewerState(tabs: [docs, blog, pane])

      #expect(session.tabs(of: ["a", "b", "missing"], except: [pane.id]) == [docs, blog])
    }
  }

  @Test func newPinsOpenAtTheirPinnedPlaceAndGonePinsLeave() async throws {
    try await withStore { _, session, _ in
      let local = ViewerEntry(id: blog.id, address: "https://example.org/post")
      session.pin(docs)
      session.pin(blog)
      session.history.setPlace(local)

      let leaving = session.syncPins(pinnedTabs: ["page:old", docs.id], open: ["page:old", docs.id], shown: session.pins)

      #expect(leaving == ["page:old"])
      #expect(session.history.place(for: docs.id) == nil)
      #expect(session.history.place(for: blog.id) == local)

      #expect(session.syncPins(pinnedTabs: [], open: [], shown: session.pins).isEmpty)
      #expect(session.history.place(for: docs.id) == docs)
    }
  }

  @Test func aModPinShowsOnlyWithItsPane() async throws {
    try await withStore { _, session, _ in
      session.pin(docs)
      session.pin(pane)

      #expect(session.shownPins { _ in false } == [docs])
      #expect(session.shownPins { $0 == ModAddress(plugin: "plugin", pane: "pane") } == [docs, pane])
    }
  }

  @Test func pinningAndUnpinningATabChangesTheProjectsPins() async throws {
    try await withStore { store, session, _ in
      session.pin(docs)
      session.pin(blog)

      #expect(session.isPinned(blog.id))
      #expect(store.pinned(in: project) == [docs, blog])

      session.unpin(docs.id)
      #expect(!session.isPinned(docs.id))
      #expect(store.pinned(in: project) == [blog])

      let renamed = ViewerEntry(id: "page:example.net", address: "https://example.net/")
      session.replacePin(blog.id, with: renamed)
      #expect(store.pinned(in: project) == [renamed])
    }
  }

  @Test func movingAPinKeepsTheHiddenPinsInPlace() async throws {
    try await withStore { store, session, _ in
      for entry in [pane, docs, blog] { session.pin(entry) }

      session.movePin(blog.id, to: 0, among: session.shownPins { _ in false })
      #expect(store.pinned(in: project) == [pane, blog, docs])

      session.movePin(blog.id, to: 5, among: session.shownPins { _ in false })
      #expect(store.pinned(in: project) == [pane, docs, blog])
    }
  }
}
