import Testing
import TheseusCore

@Suite struct ViewerCoolingTests {
  private func pages(_ uses: [Int]) -> [ViewerCooling.Page] { uses.enumerated().map { ViewerCooling.Page(id: String($0.offset + 1), lastUsed: $0.element) } }

  @Test func fourPagesStayLive() {
    #expect(ViewerCooling.pagesToCool(pages([1, 2, 3, 4]), shown: "4", driven: []) == [])
    #expect(ViewerCooling.pagesToCool(pages([]), shown: nil, driven: []) == [])
  }

  @Test func theLeastRecentlyUsedPageCoolsFirst() {
    #expect(ViewerCooling.pagesToCool(pages([5, 2, 9, 4, 7]), shown: "3", driven: []) == ["2"])
    #expect(ViewerCooling.pagesToCool(pages([5, 2, 9, 4, 7, 1, 8]), shown: "3", driven: []) == ["6", "2", "4"])
  }

  @Test func thePageOnScreenNeverCools() {
    #expect(ViewerCooling.pagesToCool(pages([1, 2, 3, 4, 5]), shown: "1", driven: []) == ["2"])
  }

  @Test func aPageAToolUsedInTheRunningTurnNeverCools() {
    #expect(ViewerCooling.pagesToCool(pages([1, 2, 3, 4, 5]), shown: "5", driven: ["1", "2"]) == ["3"])
  }

  @Test func morePagesThanTheLimitStayWhenAllAreInUse() {
    #expect(ViewerCooling.pagesToCool(pages([1, 2, 3, 4, 5, 6]), shown: "6", driven: ["1", "2", "3", "4"]) == ["5"])
    #expect(ViewerCooling.pagesToCool(pages([1, 2, 3, 4, 5, 6]), shown: "6", driven: ["1", "2", "3", "4", "5"]) == [])
  }

  @Test func theLimitCanBeSet() {
    #expect(ViewerCooling.pagesToCool(pages([3, 1, 2]), shown: nil, driven: [], limit: 1) == ["2", "3"])
  }
}
