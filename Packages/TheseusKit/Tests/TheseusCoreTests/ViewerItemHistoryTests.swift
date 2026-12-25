import Foundation
import Testing
import TheseusCore

@Suite struct ViewerItemHistoryTests {
  private let first = ViewerEntry(id: "page:example.com", address: "https://example.com/", title: "Home")
  private let next = ViewerEntry(id: "page:example.com", address: "https://example.com/next", title: "Next")

  @Test func aPlaceUpdatesTheTabWithoutChangingWhatWasKept() {
    var history = ViewerItemHistory()
    history.keep(first)
    history.setPlace(ViewerEntry(id: first.id, address: ""))

    #expect(history.item(first.id)?.entry == first)

    history.remember(next)

    #expect(history.item(first.id)?.entry == next)
    #expect(history.item(first.id)?.origin == .opened)
    #expect(history.kept().map(\.entry) == [first])
    #expect(history.opened == [next])
  }

  @Test func anUnkeptPageRetainsItsPlaceWithoutBeingAddedToOpened() {
    var history = ViewerItemHistory()
    history.remember(first)

    #expect(history.item(first.id)?.entry == first)
    #expect(history.item(first.id)?.origin == .browser)
    #expect(history.opened.isEmpty)
    #expect(history.kept().isEmpty)
  }

  @Test func aPinnedTabWithNoPlaceIsWhereItWasPinned() {
    var history = ViewerItemHistory()
    history.keep(next)

    #expect(history.item(first.id, pin: first)?.entry == first)
    #expect(history.item("page:example.org", pin: ViewerEntry(id: "page:example.org", address: "https://example.org/"))?.origin == .browser)

    history.setPlace(next)
    #expect(history.item(first.id, pin: first)?.entry == next)
  }

  @Test func rememberReportsAddressAndTitleChangesOnlyOnce() {
    var history = ViewerItemHistory()
    let titled = ViewerEntry(id: first.id, address: first.address, title: next.title)

    let kept = history.keep(first)
    let keptAgain = history.keep(first)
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
    history.keep(first)
    history.setPlace(next)

    let changed = history.remember(next)
    let repeated = history.remember(next)
    #expect(changed)
    #expect(history.opened == [next])
    #expect(!repeated)
  }

  @Test func restoredEntriesPrecedeItemsOpenedBeforeTheyWereRestored() {
    var history = ViewerItemHistory()
    let file = ViewerEntry(id: "file:/work/app/notes.md", address: "/work/app/notes.md")
    history.keep(first)
    history.keep(file)
    history.restoreOpened([next])

    #expect(history.opened == [next, file])
    #expect(history.kept().map(\.entry) == [next, file])
  }

  @Test func eachConversationsItemsFollowWhatTheUserOpened() {
    var history = ViewerItemHistory()
    let file = ViewerEntry(id: "file:/work/app/notes.md", address: "/work/app/notes.md")
    let shown = ViewerItem(id: file.id, origin: .showFile, address: file.address, session: "one", turn: 3)
    history.keep(first)
    history.setShown([shown], for: "one")
    history.setShown([ViewerItem(id: first.id, origin: .preview, address: next.address, session: "two", turn: 1)], for: "two")

    #expect(history.kept().map(\.id) == [first.id, file.id])
    #expect(history.item(file.id)?.session == "one")
    #expect(history.item(first.id)?.origin == .preview)
    let keptAgain = history.keep(file)
    #expect(!keptAgain)

    history.setShown([], for: "one")
    #expect(history.kept().map(\.id) == [first.id])
  }
}
