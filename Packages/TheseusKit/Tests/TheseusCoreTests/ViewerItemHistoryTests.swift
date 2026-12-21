import Foundation
import Testing
import TestSupport
import TheseusCore

@Suite struct ViewerItemHistoryTests {
  private let folder = URL(filePath: "/work/app", directoryHint: .isDirectory)
  private let first = ViewerEntry(id: "page:example.com", address: "https://example.com/", title: "Home")
  private let next = ViewerEntry(id: "page:example.com", address: "https://example.com/next", title: "Next")

  @Test func aPlaceUpdatesTheTabWithoutChangingWhatWasKept() {
    var history = ViewerItemHistory()
    history.keep(first, in: nil, folder: folder)
    history.setPlace(ViewerEntry(id: first.id, address: ""))

    #expect(history.item(first.id, in: nil, folder: folder)?.entry == first)

    history.remember(next)

    #expect(history.item(first.id, in: nil, folder: folder)?.entry == next)
    #expect(history.item(first.id, in: nil, folder: folder)?.origin == .opened)
    #expect(history.kept(in: nil, folder: folder).map(\.entry) == [first])
    #expect(history.opened == [next])
  }

  @Test func anUnkeptPageRetainsItsPlaceWithoutBeingAddedToOpened() {
    var history = ViewerItemHistory()
    history.remember(first)

    #expect(history.item(first.id, in: nil, folder: folder)?.entry == first)
    #expect(history.item(first.id, in: nil, folder: folder)?.origin == .browser)
    #expect(history.opened.isEmpty)
    #expect(history.kept(in: nil, folder: folder).isEmpty)
  }

  @Test func aPinnedTabWithNoPlaceIsWhereItWasPinned() {
    var history = ViewerItemHistory()
    history.keep(next, in: nil, folder: folder)

    #expect(history.item(first.id, pin: first, in: nil, folder: folder)?.entry == first)
    #expect(history.item("page:example.org", pin: ViewerEntry(id: "page:example.org", address: "https://example.org/"), in: nil, folder: folder)?.origin == .browser)

    history.setPlace(next)
    #expect(history.item(first.id, pin: first, in: nil, folder: folder)?.entry == next)
  }

  @Test func rememberReportsAddressAndTitleChangesOnlyOnce() {
    var history = ViewerItemHistory()
    let titled = ViewerEntry(id: first.id, address: first.address, title: next.title)

    let kept = history.keep(first, in: nil, folder: folder)
    let keptAgain = history.keep(first, in: nil, folder: folder)
    #expect(kept)
    #expect(!keptAgain)

    for entry in [first, titled, next] {
      let changed = history.remember(entry)
      let repeated = history.remember(entry)
      #expect(changed)
      #expect(!repeated)
    }

    #expect(history.opened == [next])
  }

  @Test func rememberUpdatesOpenedEvenWhenThePlaceMatches() {
    var history = ViewerItemHistory()
    history.keep(first, in: nil, folder: folder)
    history.setPlace(next)

    let changed = history.remember(next)
    let repeated = history.remember(next)
    #expect(changed)
    #expect(history.opened == [next])
    #expect(!repeated)
  }

  @Test func restoredEntriesPrecedeItemsOpenedBeforeTheSessionLoaded() throws {
    var history = ViewerItemHistory()
    let file = ViewerEntry(id: "file:/work/app/notes.md", address: "/work/app/notes.md")
    let emptyTranscript = try transcript([])
    history.keep(first, in: emptyTranscript, folder: folder)
    history.keep(file, in: emptyTranscript, folder: folder)
    history.restoreOpened([next])

    #expect(history.opened == [next, file])
    #expect(history.kept(in: nil, folder: folder).map(\.entry) == [first, file])
    #expect(history.kept(in: emptyTranscript, folder: folder).map(\.entry) == [next, file])
  }
}
