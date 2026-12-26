import Testing
@testable import TheseusApp

struct SidebarOpenListsTests {
  @Test func hidingKeepsTheListsToShowAgain() {
    var open = SidebarOpenLists(kinds: [.sessions, .files], isShown: true)
    open.hide()
    #expect(open.shown.isEmpty)

    open.show(or: .search)
    #expect(open.shown == [.sessions, .files])
  }

  @Test func openingOneWhileHiddenLeavesTheOthersClosed() {
    var open = SidebarOpenLists(kinds: [.sessions, .files], isShown: false)
    open.open(.search)

    #expect(open.shown == [.search])
  }

  @Test func closingTheLastListHidesTheSidebar() {
    var open = SidebarOpenLists(kinds: [.files], isShown: true)
    open.close(.files)
    #expect(!open.isShown)

    open.show(or: .sessions)
    #expect(open.shown == [.sessions])
  }
}
