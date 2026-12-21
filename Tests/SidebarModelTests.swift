import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore
@testable import TheseusUI

@MainActor
struct SidebarModelTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let project = Project(path: URL(filePath: "/tmp/app", directoryHint: .isDirectory))
  var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
  }

  /// Sessions named by their ids, last active `minutes` ago.
  func sessions(_ entries: [(id: String, minutes: Double)]) -> [Session] {
    entries.map { entry in
      let session = Session(id: entry.id, workingDirectory: project.path, updatedAt: now.addingTimeInterval(-entry.minutes * 60))
      session.appTitle = entry.id
      session.transcriptFile = project.path.appending(path: "\(entry.id).jsonl")
      session.project = project
      return session
    }
  }

  func layout(_ roots: [Session], _ style: SidebarStyle) -> [String] {
    sidebarLayout(roots, style: style, now: now, calendar: calendar).sections.map { section in "\(section.title ?? "-"): " + section.sessions.map(\.id).joined(separator: " ") }
  }

  @Test func listsNewestFirstWithoutHeaders() {
    #expect(layout(sessions([("a", 30), ("b", 5), ("c", 60)]), SidebarStyle()) == ["-: b a c"])
  }

  @Test func pinnedComeFirstUnderTheirOwnHeader() {
    let roots = sessions([("a", 30), ("b", 5), ("c", 60)])
    roots[2].isPinned = true

    #expect(layout(roots, SidebarStyle()) == ["Pinned: c", "Conversations: b a"])
  }

  @Test func groupsByDate() {
    var style = SidebarStyle()
    style.grouping = .date

    // Now is 08:00 UTC, so 20 hours back is yesterday. Sessions active within the last 8 hours go in hour groups.
    let roots = sessions([("hour", 30), ("two", 90), ("four", 3 * 60), ("eight", 7 * 60), ("yesterday", 20 * 60), ("week", 3 * 1440), ("old", 30 * 1440)])
    #expect(layout(roots, style) == ["Last Hour: hour", "Last 2 Hours: two", "Last 4 Hours: four", "Last 8 Hours: eight", "Yesterday: yesterday", "Previous 7 Days: week", "Older: old"])
  }

  @Test func groupsByStatusWithUnreadApartFromIdle() {
    var style = SidebarStyle()
    style.grouping = .status
    let roots = sessions([("read", 5), ("unread", 10), ("working", 15), ("waiting", 20)])
    roots[1].turnEndedAt = now
    roots[2].owner = SessionOwner(pid: 1, status: "busy", entrypoint: nil)
    roots[3].owner = SessionOwner(pid: 2, status: "waiting", entrypoint: nil)

    #expect(layout(roots, style) == ["Waiting: waiting", "Working: working", "Unread: unread", "Idle: read"])
    roots[1].readAt = now
    #expect(layout(roots, style) == ["Waiting: waiting", "Working: working", "Idle: read unread"])
  }

  @Test func archivedListLastUnderTheirOwnHeader() {
    let roots = sessions([("a", 5), ("b", 10)])
    roots[0].isArchived = true

    #expect(layout(roots, SidebarStyle()) == ["-: b", "Archive: a"])
  }

  @Test func subsessionsArchiveWithTheirParentAndLeaveAnUnarchivedOne() {
    let roots = sessions([("a", 5), ("b", 10)])
    let kids = sessions([("a1", 1), ("b1", 2), ("b2", 3)])
    roots[0].children = [kids[0]]
    kids[0].parent = roots[0]
    roots[1].children = [kids[1], kids[2]]
    kids[1].parent = roots[1]
    kids[2].parent = roots[1]
    roots[0].isArchived = true
    kids[1].isArchived = true
    let shown = sidebarLayout(roots, style: SidebarStyle(), now: now, calendar: calendar)

    #expect(kids[0].isArchived)
    #expect(layout(roots, SidebarStyle()) == ["-: b", "Archive: b1 a"])
    #expect(shown.children[ObjectIdentifier(roots[0])]?.map(\.id) == ["a1"])
    #expect(shown.children[ObjectIdentifier(roots[1])]?.map(\.id) == ["b2"])
  }

  @Test func archivedSessionsStayUnderArchiveWhateverTheirStatus() {
    let roots = sessions([("waiting", 5), ("working", 10), ("idle", 15)])
    roots.forEach { $0.isArchived = true }
    roots[0].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)
    roots[1].owner = SessionOwner(pid: 2, status: "busy", entrypoint: nil)
    roots[2].turnEndedAt = now
    let style = SidebarStyle(grouping: .status)

    #expect(layout(roots, style) == ["Archive: waiting working idle"])
    #expect(SidebarStatus(roots[2]) == .idle)
  }

  @Test func foldersFollowPinnedByNameAndKeepTheirSessionsOutOfTheGrouping() {
    let roots = sessions([("a", 5), ("b", 10), ("c", 15), ("d", 20), ("e", 25)])
    let folders = [SessionFolder(id: "2", name: "Zeta"), SessionFolder(id: "1", name: "Alpha"), SessionFolder(id: "3", name: "Empty")]
    roots[0].folderId = "1"
    roots[1].folderId = "2"
    roots[2].folderId = "1"
    roots[2].isPinned = true
    roots[3].folderId = "1"
    roots[3].isArchived = true
    roots[4].folderId = "gone"
    let shown = sidebarLayout(roots, folders: folders, style: SidebarStyle(), now: now, calendar: calendar)

    #expect(shown.sections.map { "\($0.folder?.id ?? "-") \($0.title ?? "-"): " + $0.sessions.map(\.id).joined(separator: " ") } == ["- Pinned: c", "1 Alpha: a", "3 Empty: ", "2 Zeta: b", "- Conversations: e", "- Archive: d"])

    let found = sidebarLayout(roots, folders: folders, style: SidebarStyle(), query: "a", now: now, calendar: calendar)
    #expect(found.sections.compactMap { $0.folder?.name } == ["Alpha"])
  }

  @Test func sortsByTitle() {
    var style = SidebarStyle()
    style.order = .title

    #expect(layout(sessions([("beta", 5), ("Alpha", 10), ("gamma", 1)]), style) == ["-: Alpha beta gamma"])
  }

  @Test func queryMatchesTitlesAndKeepsParentsOfMatchingSubsessions() {
    let rows = sessions([("Fix login", 5), ("Write docs", 10), ("Ship it", 15)])
    let child = sessions([("login helper", 1)])[0]
    rows[2].children = [child]
    let shown = sidebarLayout(rows, style: SidebarStyle(), query: "LOGIN", now: now, calendar: calendar)

    #expect(shown.sections.map { $0.sessions.map(\.id) } == [["Fix login", "Ship it"]])
    #expect(shown.children[ObjectIdentifier(rows[2])]?.map(\.id) == ["login helper"])
  }

  @Test func stylesRoundTripThroughJSON() throws {
    let style = SidebarStyle(grouping: .status, order: .title, showsPrompt: false, responseLines: 0)
    let data = try JSONEncoder().encode(style)

    #expect(try JSONDecoder().decode(SidebarStyle.self, from: data) == style)
  }
}
