import Testing
import TheseusCore

final class Visit {
  let name: String
  var isHidden = false

  init(_ name: String) { self.name = name }
}

@MainActor
struct NavigationHistoryTests {
  let pages = ["a", "b", "c", "d"].map(Visit.init)
  let shown: (Visit) -> Bool = { !$0.isHidden }

  private func history(_ visits: [Int]) -> NavigationHistory<Visit> {
    var history = NavigationHistory<Visit>()

    for visit in visits { history.visit(pages[visit]) }

    return history
  }

  private func names(_ history: NavigationHistory<Visit>, _ positions: [Int]) -> [String] { positions.map { history.entries[$0].name } }

  @Test func visitingDropsWhatWasAhead() {
    var history = history([0, 1, 2])
    history.move(to: 0)
    history.visit(pages[3])

    #expect(history.entries.map(\.name) == ["a", "d"])
    #expect(history.current === pages[3])
    #expect(history.forward(shown).isEmpty)
  }

  @Test func visitingTheCurrentEntryChangesNothing() {
    var history = history([0, 1])
    history.visit(pages[1])

    #expect(history.entries.map(\.name) == ["a", "b"])
  }

  @Test func backListsNearestFirstOnceEach() {
    let history = history([0, 1, 0, 2, 1, 3])

    #expect(names(history, history.back(shown)) == ["b", "c", "a"])
  }

  @Test func backSkipsHiddenAndTheCurrentEntry() {
    pages[1].isHidden = true
    let history = history([0, 1, 2, 1, 0])

    #expect(names(history, history.back(shown)) == ["c"])
  }

  @Test func forwardListsWhatIsAhead() {
    var history = history([0, 1, 2, 3])
    history.move(to: 1)

    #expect(names(history, history.forward(shown)) == ["c", "d"])
    #expect(names(history, history.back(shown)) == ["a"])
  }

  @Test func removingTheCurrentEntryFallsBack() {
    var history = history([0, 1, 2])
    history.remove(pages[2])

    #expect(history.current === pages[1])
    #expect(history.entries.map(\.name) == ["a", "b"])
  }

  @Test func removingMergesNeighbors() {
    var history = history([0, 1, 0, 2])
    history.remove(pages[1])

    #expect(history.entries.map(\.name) == ["a", "c"])
    #expect(history.current === pages[2])
  }

  @Test func removingTheFirstAndCurrentEntryLeavesNoneCurrent() {
    var history = history([0, 1])
    history.move(to: 0)
    history.remove(pages[0])

    #expect(history.current == nil)
    #expect(names(history, history.forward(shown)) == ["b"])
  }

  @Test func uniqueKeepsFirstVisitOrder() {
    let history = history([2, 0, 2, 1])

    #expect(history.unique.map(\.name) == ["c", "a", "b"])
  }
}
