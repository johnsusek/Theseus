import TabKit
import Testing
@testable import TheseusUI

@MainActor @Suite struct ViewerTabsTests {
  private func tab(_ id: String) -> TabItem { TabItem(id: id, title: id) }

  private func ids(_ tabs: ViewerTabs) -> [String] { tabs.group.items.map(\.id) }

  @Test func aNewViewerShowsTheStartPage() {
    let tabs = ViewerTabs()

    #expect(ids(tabs) == [ViewerTabs.homeId])
    #expect(tabs.isHomeSelected)
  }

  @Test func anItemOpenedFromTheStartPageTakesItsPlace() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"))
    tabs.openHome()
    tabs.open(tab("b"))
    #expect(ids(tabs) == ["a", "b"])
    #expect(tabs.selection == "b")
  }

  @Test func backFromAnItemOpenedFromTheStartPageBringsTheStartPageBack() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"))
    tabs.openHome()
    tabs.open(tab("b"))
    #expect(tabs.fromHome == ["a", "b"])
    tabs.backToHome(from: "b")
    #expect(ids(tabs) == ["a", ViewerTabs.homeId])
    #expect(tabs.isHomeSelected)
    #expect(tabs.homeForward == "b")
    tabs.open(tab("b"))
    #expect(ids(tabs) == ["a", "b"])
    #expect(tabs.homeForward == nil)
  }

  @Test func anItemOpenedBesideTheStartPageHasNoWayBack() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"))
    tabs.open(tab("b"))
    #expect(tabs.fromHome == ["a"])
    tabs.close("a")
    #expect(tabs.fromHome.isEmpty)
  }

  @Test func theFirstItemOpenedWhileAPinnedTabShowsTakesTheStartPagesPlace() {
    var tabs = ViewerTabs()

    tabs.group.open(TabItem(id: "pin", title: "pin", isPinned: true))
    tabs.group.move("pin", to: 0)
    tabs.open(tab("a"))
    #expect(ids(tabs) == ["pin", "a"])
    #expect(tabs.selection == "a")
  }

  @Test func anItemOpenedInTheBackgroundLeavesTheStartPage() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"), selecting: false)
    #expect(ids(tabs) == [ViewerTabs.homeId, "a"])
    #expect(tabs.isHomeSelected)
  }

  @Test func thereIsOnlyOneStartPage() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"))
    tabs.openHome()
    tabs.group.select("a")
    tabs.openHome()
    #expect(ids(tabs) == ["a", ViewerTabs.homeId])
    #expect(tabs.isHomeSelected)
  }

  @Test func closingTheLastTabLeavesTheStartPage() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"))
    tabs.close("a")
    #expect(ids(tabs) == [ViewerTabs.homeId])
  }

  @Test func closedTabsReopenLatestFirstAndTheStartPageIsNotOne() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"))
    tabs.open(tab("b"))
    tabs.open(tab("c"))
    tabs.apply(.closeOthers("c"))
    tabs.close("c")
    tabs.close(ViewerTabs.homeId)
    #expect(tabs.popClosed() == "c")

    tabs.open(tab("a"))
    #expect(tabs.closed == ["b"])
  }

  @Test func closedTabsListEachTabOnceAndOnlyTheLatest() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"))
    tabs.close("a")
    tabs.group.open(tab("a"))
    tabs.close("a")
    #expect(tabs.closed == ["a"])

    for index in 0...ViewerTabs.closedLimit {
      tabs.open(tab("\(index)"))
      tabs.close("\(index)")
    }

    #expect(tabs.closed.count == ViewerTabs.closedLimit)
    #expect(tabs.closed.last == "\(ViewerTabs.closedLimit)")
    #expect(!tabs.closed.contains("a"))
  }

  @Test func aDiscardedTabIsNotClosed() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"))
    tabs.discard("a")
    tabs.discard(ViewerTabs.homeId)
    #expect(tabs.closed.isEmpty)
    #expect(ids(tabs) == [ViewerTabs.homeId])
  }

  @Test func aRenamedTabKeepsItsPlacePinAndSelection() {
    var tabs = ViewerTabs()

    tabs.open(tab("a"))
    tabs.open(tab("b"))
    tabs.open(tab("c"))
    tabs.group.setPinned(true, for: "b")
    tabs.rename("b", to: tab("b2"))
    #expect(ids(tabs) == ["a", "b2", "c"])
    #expect(tabs.group.items[1].isPinned)
    #expect(tabs.selection == "c")

    tabs.group.select("b2")
    tabs.rename("b2", to: tab("a"))
    #expect(ids(tabs) == ["a", "c"])
    #expect(tabs.selection == "a")
  }
}
