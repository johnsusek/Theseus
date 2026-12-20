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
    let page = Page(id: pages.nextId(), itemId: itemId)

    pages.open(page, attach: { _ in })
    return page
  }

  @Test func recentPagesFollowItemChangesWhileBrowserIdsStayStable() {
    let pages = ViewerPages<Page> { $0 }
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
    let pages = ViewerPages<Page> { $0 }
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
    let pages = ViewerPages<Page> { $0 }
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

  @Test func eachKindCoolsToItsOwnCount() {
    let pages = ViewerPages<Page> { $0 }
    let web = (1...5).map { add(pages, itemId: "page:site-\($0)") }
    let native = (1...5).map { add(pages, itemId: "page:mount://app/\($0)") }
    let isWeb = { (page: Page) in web.contains { $0 === page } }

    #expect(pages.coolingCandidates(shown: web[4], among: isWeb).map(\.id) == [web[0].id])
    #expect(pages.coolingCandidates(shown: web[4], among: { !isWeb($0) }).map(\.id) == [native[0].id])
    #expect(pages.coolingCandidates(shown: nil, limit: 0, among: { !isWeb($0) }).count == native.count)
  }

  @Test func aPageUsedAgainWhileItsPictureIsTakenIsNoLongerToCool() {
    let pages = ViewerPages<Page> { $0 }
    let loaded = (1...5).map { add(pages, itemId: "item-\($0)") }

    #expect(pages.coolingCandidates(shown: loaded[4]).map(\.id) == [loaded[0].id])
    #expect(pages.stillToCool(loaded[0], shown: loaded[4], onScreen: nil))

    pages.use(loaded[0])

    #expect(!pages.stillToCool(loaded[0], shown: loaded[4], onScreen: nil))
    #expect(pages.coolingCandidates(shown: loaded[4]).map(\.id) == [loaded[1].id])
  }

  @Test func thePageOnScreenStaysWhenEveryPageCoolsWhileItsPictureIsTaken() {
    let pages = ViewerPages<Page> { $0 }
    let loaded = (1...2).map { add(pages, itemId: "item-\($0)") }

    #expect(pages.coolingCandidates(shown: nil, limit: 0).count == 2)
    #expect(pages.stillToCool(loaded[1], shown: nil, onScreen: nil, limit: 0))
    #expect(!pages.stillToCool(loaded[1], shown: nil, onScreen: loaded[1], limit: 0))
    #expect(pages.stillToCool(loaded[0], shown: nil, onScreen: loaded[1], limit: 0))
  }

  @Test func eachKindNumbersItsOwnPages() {
    let pages = ViewerPages<Page> { $0 }

    #expect([pages.nextId(in: "native"), pages.nextId(in: "native")] == ["1", "2"])
    #expect(pages.nextId(in: "web") == "1")
    #expect(pages.nextId(in: "native") == "3")
    #expect(pages.nextId() == "1")
  }
}
