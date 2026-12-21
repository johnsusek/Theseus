import Testing
import TheseusCore

struct PlaceHistoryTests {
  @Test func visitingTheCurrentPlaceAddsNothing() {
    var history = PlaceHistory<String>()
    history.visit("all")
    history.visit("all")
    #expect(history.entries.map(\.place) == ["all"])
    #expect(history.back.isEmpty && history.forward.isEmpty)
  }

  @Test func backAndForwardListEachPlaceOnceNearestFirst() {
    var history = PlaceHistory<String>()

    for place in ["all", "skills", "all", "hooks", "doctor"] { history.visit(place) }

    #expect(history.back.map { history.entries[$0].place } == ["hooks", "all", "skills"])
    #expect(history.move(to: 1)?.place == "skills")
    #expect(history.back.map { history.entries[$0].place } == ["all"])
    #expect(history.forward.map { history.entries[$0].place } == ["all", "hooks", "doctor"])
  }

  @Test func visitingAfterGoingBackDropsWhatWasAhead() {
    var history = PlaceHistory<String>()

    for place in ["all", "skills", "hooks"] { history.visit(place) }

    _ = history.move(to: 0)
    history.visit("doctor")
    #expect(history.entries.map(\.place) == ["all", "doctor"])
    #expect(history.forward.isEmpty)
  }

  @Test func remembersTheRowSelectedInEachPlace() {
    var history = PlaceHistory<String>()
    history.visit("skills")
    history.remember("writer")
    history.visit("hooks")
    history.remember("PreToolUse")

    #expect(history.move(to: 0)?.selection == AnyHashable("writer"))
    #expect(history.current?.selection == AnyHashable("writer"))
    #expect(history.move(to: 7) == nil)
    #expect(history.current?.place == "skills")
  }
}
