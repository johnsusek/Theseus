import Testing
import TheseusCore

@MainActor @Suite struct ViewerPagesTests {
  private final class Page: ViewerPage {
    let id: String
    var itemId: String
    var lastUsed = 0

    init(id: String, itemId: String) {
      self.id = id
      self.itemId = itemId
    }
  }

  private func add(_ pages: ViewerPages<Page>, itemId: String) -> Page {
    pages.open({ Page(id: $0, itemId: itemId) }, attach: { _ in })
  }

  @Test func recentPagesFollowItemChangesWhileBrowserIdsStayStable() {
    let pages = ViewerPages<Page>()
    let first = add(pages, itemId: "page:example.com")
    let second = add(pages, itemId: first.itemId)

    #expect(pages.mostRecent(for: first.itemId) === second)

    pages.drive(first)

    #expect(pages.mostRecent(for: first.itemId) === first)

    second.itemId = "page:example.org"

    #expect(pages.mostRecent(for: second.itemId) === second)
    #expect(pages.page(withId: "2") === second)
  }

  @Test func endingTheTurnMakesDrivenPagesEligibleForCooling() {
    let pages = ViewerPages<Page>()
    let loaded = (1...6).map { add(pages, itemId: "item-\($0)") }
    let shown = loaded[0]
    pages.drive(loaded[1])
    pages.drive(loaded[2])
    pages.drive(loaded[3])
    pages.drive(loaded[4])
    pages.drive(loaded[5])

    #expect(pages.coolingCandidates(shown: shown).isEmpty)
    #expect(pages.finishDriving())
    #expect(pages.coolingCandidates(shown: shown).map(\.id) == ["2", "3"])
    #expect(!pages.finishDriving())
  }

  @Test func unloadingOnePageKeepsItsSiblingAndClosingTheItemRemovesIt() {
    let pages = ViewerPages<Page>()
    let first = add(pages, itemId: "page:example.com")
    let second = add(pages, itemId: first.itemId)
    let other = add(pages, itemId: "page:example.org")
    pages.drive(second)

    #expect(pages.remove(first))
    #expect(!pages.contains(first))
    #expect(!pages.remove(first))
    #expect(pages.mostRecent(for: first.itemId) === second)

    var closing: [String] = []
    pages.removeAll(for: first.itemId) { closing.append($0.id) }

    #expect(closing == [second.id])
    #expect(pages.loaded.map(\.id) == [other.id])
    #expect(!pages.finishDriving())

    pages.removeAll { closing.append($0.id) }

    #expect(closing == [second.id, other.id])
    #expect(pages.loaded.isEmpty)
    #expect(add(pages, itemId: "page:example.net").id == "4")
  }
}
