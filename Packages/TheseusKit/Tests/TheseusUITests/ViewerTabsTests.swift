import TabKit
import Testing
@testable import TheseusUI

@MainActor @Suite struct ViewerTabsTests {
  private let home = ViewerTabs.homeId

  private func strip(_ tabs: ViewerTabs, pinned: [String] = []) -> TabGroup {
    tabs.group(pinned: pinned) { id, isPinned in TabItem(id: id, title: id.uppercased(), isPinned: isPinned) }
  }

  private func ids(_ tabs: ViewerTabs, pinned: [String] = []) -> [String] { strip(tabs, pinned: pinned).items.map(\.id) }

  @Test func aNewViewerShowsTheStartPage() {
    let tabs = ViewerTabs()

    #expect(ids(tabs) == [home])
    #expect(tabs.isHomeSelected)
  }

  @Test func theStripShowsThePinsFirstThenTheOpenTabs() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.open("b", pinned: [])
    tabs.open("p2", selecting: false, pinned: [])

    let group = strip(tabs, pinned: ["p1", "p2"])
    #expect(group.items.map(\.id) == ["p1", "p2", "a", "b"])
    #expect(group.items.map(\.isPinned) == [true, true, false, false])
    #expect(group.items.map(\.title) == ["P1", "P2", "A", "B"])
    #expect(group.selection == "b")
  }

  @Test func aPreviewTakesTheOldPreviewsPlaceUntilOpenedToStay() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.openPreview("b", pinned: [])
    tabs.open("c", pinned: [])
    tabs.openPreview("d", pinned: [])
    #expect(ids(tabs) == ["a", "d", "c"])
    #expect(strip(tabs).items.map(\.isPreview) == [false, true, false])
    #expect(tabs.selection == "d")

    tabs.openPreview("a", pinned: [])
    #expect(ids(tabs) == ["a", "d", "c"])
    #expect(tabs.preview == "d")

    tabs.open("d", pinned: [])
    tabs.openPreview("e", pinned: [])
    #expect(ids(tabs) == ["a", "d", "c", "e"])

    tabs.close("e", pinned: [])
    #expect(tabs.preview == nil)
  }

  @Test func theSameTabsMakeTheSameGroup() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: ["p"])
    tabs.markActivity("p")
    #expect(strip(tabs, pinned: ["p"]) == strip(tabs, pinned: ["p"]))
  }

  @Test func activityShowsUntilTheTabIsSelected() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.open("b", pinned: [])
    tabs.markActivity("a")
    #expect(strip(tabs).items.map(\.hasActivity) == [true, false])

    tabs.select("a")
    #expect(strip(tabs).items.map(\.hasActivity) == [false, false])
    #expect(tabs.activity.isEmpty)
  }

  @Test func anItemOpenedFromTheStartPageTakesItsPlace() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.openHome()
    tabs.open("b", pinned: [])
    #expect(ids(tabs) == ["a", "b"])
    #expect(tabs.selection == "b")
  }

  @Test func backFromAnItemOpenedFromTheStartPageBringsTheStartPageBack() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.openHome()
    tabs.open("b", pinned: [])
    #expect(tabs.fromHome == ["a", "b"])
    tabs.backToHome(from: "b", pinned: [])
    #expect(ids(tabs) == ["a", home])
    #expect(tabs.isHomeSelected)
    #expect(tabs.homeForward == "b")
    tabs.open("b", pinned: [])
    #expect(ids(tabs) == ["a", "b"])
    #expect(tabs.homeForward == nil)
  }

  @Test func anItemOpenedBesideTheStartPageHasNoWayBack() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.open("b", pinned: [])
    #expect(tabs.fromHome == ["a"])
    tabs.close("a", pinned: [])
    #expect(tabs.fromHome.isEmpty)
  }

  @Test func theFirstItemOpenedWhileAPinnedTabShowsTakesTheStartPagesPlace() {
    var tabs = ViewerTabs()

    tabs.discard(home, pinned: ["pin"])
    tabs.select("pin")
    tabs.open("a", pinned: ["pin"])
    #expect(ids(tabs, pinned: ["pin"]) == ["pin", "a"])
    #expect(tabs.selection == "a")
  }

  @Test func openingAPinSelectsIt() {
    var tabs = ViewerTabs()

    tabs.open("pin", pinned: ["pin"])
    #expect(tabs.ids == [home])
    #expect(tabs.selection == "pin")
  }

  @Test func anItemOpenedInTheBackgroundLeavesTheStartPage() {
    var tabs = ViewerTabs()

    tabs.open("a", selecting: false, pinned: [])
    #expect(ids(tabs) == [home, "a"])
    #expect(tabs.isHomeSelected)
  }

  @Test func thereIsOnlyOneStartPage() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.openHome()
    tabs.select("a")
    tabs.openHome()
    #expect(ids(tabs) == ["a", home])
    #expect(tabs.isHomeSelected)
  }

  @Test func closingTheSelectedTabSelectsTheOneBeforeIt() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: ["p"])
    tabs.open("b", pinned: ["p"])
    tabs.select("a")
    tabs.close("a", pinned: ["p"])
    #expect(tabs.ids == ["b"])
    #expect(tabs.selection == "p")
  }

  @Test func closeOthersKeepsThePins() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: ["p"])
    tabs.open("b", pinned: ["p"])
    tabs.select("p")
    tabs.apply(.closeOthers("b"), pinned: ["p"])
    #expect(ids(tabs, pinned: ["p"]) == ["p", "b"])
    #expect(tabs.selection == "p")
  }

  @Test func aMoveTakesAnIndexAmongEveryTab() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: ["p"])
    tabs.open("b", pinned: ["p"])
    tabs.apply(.move("b", to: 1), pinned: ["p"])
    #expect(tabs.ids == ["b", "a"])
    #expect(tabs.selection == "b")
  }

  @Test func aMoveOfATabThatLeftDoesNothing() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.open("b", pinned: [])
    tabs.apply(.move("gone", to: 0), pinned: [])
    #expect(tabs.ids == ["a", "b"])
    #expect(tabs.selection == "b")
  }

  @Test func cyclingGoesAroundThePinsToo() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: ["p"])
    tabs.cycle(1, pinned: ["p"])
    #expect(tabs.selection == "p")
    tabs.cycle(-1, pinned: ["p"])
    #expect(tabs.selection == "a")
  }

  @Test func closingTheLastTabLeavesTheStartPage() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.close("a", pinned: [])
    #expect(ids(tabs) == [home])
  }

  @Test func closedTabsReopenLatestFirstAndTheStartPageIsNotOne() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.open("b", pinned: [])
    tabs.open("c", pinned: [])
    tabs.apply(.closeOthers("c"), pinned: [])
    tabs.close("c", pinned: [])
    tabs.close(home, pinned: [])
    #expect(tabs.popClosed() == "c")

    tabs.open("a", pinned: [])
    #expect(tabs.closed == ["b"])
  }

  @Test func aClosedPinGoesOnTheClosedList() {
    var tabs = ViewerTabs()

    tabs.close("p", pinned: ["p"])
    #expect(tabs.closed == ["p"])
  }

  @Test func closedTabsListEachTabOnceAndOnlyTheLatest() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.close("a", pinned: [])
    tabs.open("a", pinned: [])
    tabs.close("a", pinned: [])
    #expect(tabs.closed == ["a"])

    for index in 0...ViewerTabs.closedLimit {
      tabs.open("\(index)", pinned: [])
      tabs.close("\(index)", pinned: [])
    }

    #expect(tabs.closed.count == ViewerTabs.closedLimit)
    #expect(tabs.closed.last == "\(ViewerTabs.closedLimit)")
    #expect(!tabs.closed.contains("a"))
  }

  @Test func aDiscardedTabIsNotClosed() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.discard("a", pinned: [])
    tabs.discard(home, pinned: [])
    #expect(tabs.closed.isEmpty)
    #expect(ids(tabs) == [home])
  }

  @Test func aRenamedTabKeepsItsPlaceAndSelection() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.open("b", pinned: [])
    tabs.open("c", pinned: [])
    tabs.rename("b", to: "b2", pinned: [])
    #expect(ids(tabs) == ["a", "b2", "c"])
    #expect(tabs.selection == "c")

    tabs.select("b2")
    tabs.rename("b2", to: "a", pinned: [])
    #expect(ids(tabs) == ["a", "c"])
    #expect(tabs.selection == "a")
  }

  @Test func aRenamedPinsSelectionFollowsIt() {
    var tabs = ViewerTabs()

    tabs.select("p")
    tabs.rename("p", to: "p2", pinned: ["p"])
    #expect(tabs.selection == "p2")
  }

  @Test func restoringPutsBackTheSavedTabsAndSelection() {
    var tabs = ViewerTabs()

    tabs.restore([home, "a", "p"], selection: "p", pinned: ["p"])
    #expect(ids(tabs, pinned: ["p"]) == ["p", home, "a"])
    #expect(tabs.selection == "p")

    tabs.restore(["a"], selection: "gone", pinned: [])
    #expect(tabs.selection == "a")

    tabs.restore([], selection: nil, pinned: [])
    #expect(ids(tabs) == [home])
    #expect(tabs.isHomeSelected)
  }

  @Test func aPinThatLeavesClosesUnlessKept() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: ["p1", "p2"])
    tabs.select("p2")
    tabs.repin(from: ["p1", "p2"], to: [], keeping: [])
    #expect(ids(tabs) == ["a"])
    #expect(tabs.selection == "a")

    tabs.repin(from: ["p3"], to: [], keeping: ["p3"])
    #expect(tabs.ids == ["p3", "a"])
  }

  @Test func aTabThatBecomesAPinLeavesTheOpenTabs() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: [])
    tabs.open("b", pinned: [])
    tabs.repin(from: [], to: ["b"], keeping: [])
    #expect(tabs.ids == ["a"])
    #expect(tabs.selection == "b")
    #expect(ids(tabs, pinned: ["b"]) == ["b", "a"])
  }

  @Test func aRenamedPinKeepsTheSelectionWhenTheOldPinLeaves() {
    var tabs = ViewerTabs()

    tabs.open("a", pinned: ["old"])
    tabs.select("old")
    tabs.rename("old", to: "new", pinned: ["old"])
    tabs.repin(from: ["old"], to: ["new"], keeping: [])
    #expect(tabs.selection == "new")
    #expect(ids(tabs, pinned: ["new"]) == ["new", "a"])
  }
}
