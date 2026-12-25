import Foundation
import Testing
import TheseusCore

@MainActor
struct ViewerRecordTests {
  private let project = URL(filePath: "/work/app", directoryHint: .isDirectory)
  private let docs = ViewerEntry(id: "page:example.com", address: "https://example.com/", title: "Docs")
  private let blog = ViewerEntry(id: "page:example.org", address: "https://example.org/", title: "Blog")
  private let pane = ViewerEntry(id: "page:mod://plugin/pane", address: "mod://plugin/pane", title: "Pane")

  /// Runs `body` on a store and the project's state in a new folder, which goes once the store's writes have finished.
  private func withStore(_ body: (ViewerStore, ViewerRecord, URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let store = ViewerStore(directory: folder)
    let states = ProjectStates(directory: folder)

    try await body(store, ViewerRecord(store: store, key: project.path, project: states.state(of: project)), folder)
    await store.flush()
    withExtendedLifetime(states) {}

    if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
  }

  @Test func savingWritesTheTabsSelectionAndMovedPinPlaces() async throws {
    try await withStore { store, record, folder in
      let moved = ViewerEntry(id: blog.id, address: "https://example.org/post", title: "Post")
      record.pin(blog)
      #expect(record.restore() == nil)
      record.history.keep(docs)
      record.history.setPlace(moved)

      let items = [docs.id: docs, blog.id: moved]
      record.save(tabs: [blog.id, ViewerRecord.homeId, docs.id, "blank"], selection: docs.id) { id in items[id] ?? ViewerEntry(id: id, address: "") }
      await store.flush()

      let saved = ViewerStore(directory: folder)[project.path]
      #expect(saved == ViewerState(opened: [docs], tabs: [ViewerEntry(id: ViewerRecord.homeId, address: ""), docs], places: [moved], selection: docs.id))
    }
  }

  @Test func restoringBringsBackTheSavedTabsSelectionAndPlaces() async throws {
    try await withStore { store, record, _ in
      let place = ViewerEntry(id: blog.id, address: "https://example.org/post", title: "Post")
      let state = ViewerState(opened: [docs], tabs: [ViewerEntry(id: ViewerRecord.homeId, address: ""), docs], places: [place], selection: docs.id)
      store[project.path] = state

      #expect(record.restore() == state)
      #expect(record.history.opened == [docs])
      #expect(record.history.place(for: docs.id) == docs)
      #expect(record.history.place(for: blog.id) == place)
      #expect(record.history.place(for: ViewerRecord.homeId) == nil)
    }
  }

  @Test func eachKeyKeepsItsOwnTabs() async throws {
    try await withStore { store, record, folder in
      let quick = ViewerRecord(store: store, key: "quick:" + project.path, project: ProjectStates(directory: folder).state(of: project))
      record.save(tabs: [docs.id], selection: docs.id) { _ in docs }
      quick.save(tabs: [blog.id], selection: blog.id) { _ in blog }

      #expect(store[project.path]?.tabs == [docs])
      #expect(store["quick:" + project.path]?.tabs == [blog])
    }
  }

  @Test func pinnedTabsAreTheProjectsTabLinks() async throws {
    try await withStore { _, record, folder in
      let file = ViewerEntry(id: ViewerItems.fileId(URL(filePath: "/work/app/notes.md")), address: "/work/app/notes.md")
      record.pin(docs)
      record.pin(file)
      // A page with no site has an id its address does not give back, so it cannot be pinned.
      record.pin(ViewerEntry(id: "page:blank-1", address: "about:blank"))

      let links = ProjectStates(directory: folder).state(of: project).pinnedTabs
      #expect(links == [ItemLink(.tab, project: project, key: docs.address, title: docs.title), ItemLink(.tab, project: project, key: file.address, title: "")])
      #expect(record.pins == [docs, file])
      #expect(record.pin(for: file.id) == file)
    }
  }

  @Test func aModPinShowsOnlyWithItsPane() async throws {
    try await withStore { _, record, _ in
      record.pin(docs)
      record.pin(pane)

      #expect(record.shownPins { _ in false } == [docs])
      #expect(record.shownPins { $0 == ModAddress(plugin: "plugin", pane: "pane") } == [docs, pane])
    }
  }

  @Test func pinningAndUnpinningATabChangesTheProjectsPins() async throws {
    try await withStore { _, record, folder in
      record.pin(docs)
      record.pin(blog)
      record.pin(ViewerEntry(id: "blank", address: ""))

      #expect(record.isPinned(blog.id))
      #expect(record.pins == [docs, blog])

      record.unpin(docs.id)
      #expect(!record.isPinned(docs.id))
      #expect(record.pins == [blog])

      let renamed = ViewerEntry(id: "page:example.net", address: "https://example.net/")
      record.replacePin(blog.id, with: renamed)
      #expect(record.pins == [renamed])
      #expect(ProjectStates(directory: folder).state(of: project).pinnedTabs.compactMap(ViewerEntry.init(tab:)) == [renamed])
    }
  }

  @Test func anUnpinnedTabOpensWhereItWasPinned() async throws {
    try await withStore { _, record, _ in
      let artifact = ViewerEntry(id: "page:mount://notes/main", address: "mount://notes/main", title: "Notes")
      record.pin(artifact)
      record.pin(docs)

      for entry in [artifact, docs] {
        record.unpin(entry.id)
        #expect(record.history.item(entry.id, pin: record.pin(for: entry.id))?.address == entry.address)
      }
    }
  }

  @Test func changingThePinsKeepsALinkThatGivesNoTab() async throws {
    try await withStore { store, _, folder in
      let states = ProjectStates(directory: folder)
      let state = states.state(of: project)
      let blank = ItemLink(.tab, project: project, key: "about:blank", title: "")
      let renamed = ViewerEntry(id: "page:example.net", address: "https://example.net/")
      state.setPinnedTabs([blank])
      let record = ViewerRecord(store: store, key: project.path, project: state)

      for entry in [docs, blog] { record.pin(entry) }

      record.movePin(blog.id, to: 0, among: record.pins)
      record.replacePin(docs.id, with: renamed)
      record.unpin(blog.id)

      let expected = [blank, ItemLink(.tab, project: project, key: renamed.address, title: "")]
      #expect(state.pinnedTabs == expected)
      #expect(ProjectStates(directory: folder).state(of: project).pinnedTabs == expected)
      withExtendedLifetime(states) {}
    }
  }

  @Test func movingAPinKeepsTheHiddenPinsInPlace() async throws {
    try await withStore { _, record, _ in
      for entry in [pane, docs, blog] { record.pin(entry) }

      record.movePin(blog.id, to: 0, among: record.shownPins { _ in false })
      #expect(record.pins == [pane, blog, docs])

      record.movePin(blog.id, to: 5, among: record.shownPins { _ in false })
      #expect(record.pins == [pane, docs, blog])
    }
  }
}
