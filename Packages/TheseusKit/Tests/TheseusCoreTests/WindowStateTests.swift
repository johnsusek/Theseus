import CoreGraphics
import Foundation
import Testing
import TheseusCore

struct WindowStateTests {
  /// A window of `project` at `x` with the bottom panel and the jump bar open, showing session "shown".
  func window(_ project: String, x: CGFloat = 0) -> WindowState {
    var state = WindowState(project: project, session: "shown", frame: CGRect(x: x, y: 0, width: 800, height: 600))
    state.showsBottomPanel = true
    state.showsJumpBar = true
    return state
  }

  @Test func closingKeepsOneWindowPerProjectNewestFirst() {
    var saved = SavedWindows()
    saved.close(window("/a", x: 1))
    saved.close(window("/b"))
    saved.close(window("/a", x: 2))

    #expect(saved.closed.map(\.project) == ["/a", "/b"])
    #expect(saved.closed.first?.frame.minX == 2)
  }

  @Test func closingDropsTheOldestPastTheLimit() {
    var saved = SavedWindows()

    for index in 0...SavedWindows.closedLimit { saved.close(window("/\(index)")) }

    #expect(saved.closed.count == SavedWindows.closedLimit)
    #expect(saved.closed.first?.project == "/\(SavedWindows.closedLimit)")
    #expect(!saved.closed.contains { $0.project == "/0" })
  }

  @Test func aProjectOpenedAgainComesBackWhereItsWindowLastWas() {
    let saved = SavedWindows(closed: [window("/b", x: 5), window("/a", x: 9)])
    let start = saved.start(for: "/a", front: [window("/c")])

    #expect(start.frame.minX == 9)
    #expect(start.showsBottomPanel)
    #expect(start.session == nil)
  }

  @Test func aSecondWindowCopiesTheProjectsFrontWindow() {
    let saved = SavedWindows(closed: [window("/a", x: 9)])
    let start = saved.start(for: "/a", front: [window("/c"), window("/a", x: 4), window("/a", x: 7)])

    #expect(start.frame.minX == 4)
    #expect(start.showsJumpBar)
    #expect(!start.showsBottomPanel)
    #expect(start.session == nil)
  }

  @Test func aNewProjectCopiesTheFrontWindowElseTheLastClosed() {
    let saved = SavedWindows(closed: [window("/b", x: 5)])
    let copy = saved.start(for: "/new", front: [window("/c", x: 3)])
    let afterClosing = saved.start(for: "/new", front: [])

    #expect(copy.project == "/new")
    #expect(copy.frame.minX == 3)
    #expect(copy.showsJumpBar)
    #expect(!copy.showsBottomPanel)
    #expect(afterClosing.frame.minX == 5)
    #expect(!afterClosing.showsBottomPanel)
  }

  @Test func theFirstWindowStartsWithTheDefaults() {
    let start = SavedWindows().start(for: "/new", front: [])

    #expect(start == WindowState(project: "/new"))
    #expect(start.frame.isEmpty)
    #expect(start.showsSidebar)
    #expect(!start.showsViewer && !start.showsJumpBar && !start.showsHistoryBar && !start.showsBottomPanel)
  }

  @Test func aFrameOnNoScreenCountsAsEmpty() {
    let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
    let partlyOn = CGRect(x: 3200, y: 500, width: 800, height: 600)

    #expect(onScreen(partlyOn, screens: screens) == partlyOn)
    #expect(onScreen(CGRect(x: -2000, y: 0, width: 800, height: 600), screens: screens).isEmpty)
    #expect(onScreen(CGRect(x: 100, y: 100, width: 800, height: 600), screens: []).isEmpty)
  }

  /// Every field is off its default, so a field the decoder leaves out fails the comparison.
  @Test func theSavedWindowsRoundTripThroughJSONWithTheirSidebars() throws {
    var picked = window("/a")
    picked.showsSidebar = false
    picked.showsViewer = true
    picked.showsHistoryBar = true
    picked.sidebar.lists = ["sessions", "memories"]
    picked.sidebar.listHeights = ["sessions": 0.6, "memories": 0.4]
    picked.sidebar.sessions.order = .title
    picked.sidebar.sessions.grouping = .status
    picked.sidebar.sessions.showsPrompt = false
    picked.sidebar.sessions.responseLines = 0
    picked.sidebar.showsFilterBar = false
    picked.sidebar.memoryOrder = .modified
    picked.sidebar.memoryGrouping = .date
    picked.sidebar.skillGrouping = .none
    let saved = SavedWindows(open: [picked], closed: [window("/b", x: 5)])
    let decoded = try JSONDecoder().decode(SavedWindows.self, from: JSONEncoder().encode(saved))

    #expect(decoded == saved)
    #expect(decoded.open.first?.sidebar == picked.sidebar)
  }

  @Test func aWindowSavedWithoutANewerFieldKeepsTheRest() throws {
    let json = #"{"open": [{"project": "/a", "session": "s", "frame": [[1, 2], [800, 600]], "showsJumpBar": true, "sidebar": {"memoryOrder": 1, "sessions": {"order": 3}}}], "closed": []}"#
    let state = try #require(try JSONDecoder().decode(SavedWindows.self, from: Data(json.utf8)).open.first)

    #expect(state.session == "s")
    #expect(state.frame == CGRect(x: 1, y: 2, width: 800, height: 600))
    #expect(state.showsJumpBar)
    #expect(state.showsSidebar)
    #expect(state.sidebar.memoryOrder == .modified)
    #expect(state.sidebar.showsFilterBar)
    #expect(state.sidebar.sessions.order == .title)
    #expect(state.sidebar.sessions.responseLines == 2)
  }

  @Test func aCopyKeepsTheSidebarChoices() {
    var front = window("/c")
    front.sidebar.sessions.grouping = .date
    front.sidebar.memoryOrder = .modified

    #expect(SavedWindows().start(for: "/new", front: [front]).sidebar == front.sidebar)
  }
}
