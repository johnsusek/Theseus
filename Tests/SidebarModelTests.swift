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

  @Test func groupsByTopicInListOrderWithUnsortedLast() {
    let style = SidebarStyle(grouping: .topics)
    let roots = sessions([("login", 5), ("docs", 10), ("new", 15), ("logout", 20)])
    var asked: [String] = []
    let topics = { (sessions: [Session]) -> [String: String] in
      asked = sessions.map(\.id)
      return ["login": "Auth", "logout": "Auth", "docs": "README"]
    }
    let titles = { (layout: SidebarLayout) in layout.sections.map { section in "\(section.title ?? "-"): " + section.sessions.map(\.id).joined(separator: " ") } }

    #expect(titles(sidebarLayout(roots, style: style, now: now, topics: topics)) == ["Auth: login logout", "README: docs", "Unsorted: new"])
    #expect(asked == ["login", "docs", "new", "logout"])
    #expect(titles(sidebarLayout(roots, style: style, now: now, topics: nil)) == ["-: login docs new logout"])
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

  @Test func archivedShowOnlyWhenAsked() {
    var style = SidebarStyle()
    let roots = sessions([("a", 5), ("b", 10)])
    roots[0].isArchived = true

    #expect(layout(roots, style) == ["-: b"])

    style.showsArchived = true
    #expect(layout(roots, style) == ["-: a b"])
  }

  @Test func archivedActiveSessionsStillShow() {
    let roots = sessions([("waiting", 5), ("working", 10), ("idle", 15)])
    roots.forEach { $0.isArchived = true }
    roots[0].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)
    roots[1].owner = SessionOwner(pid: 2, status: "busy", entrypoint: nil)
    roots[2].turnEndedAt = now
    let style = SidebarStyle(grouping: .status)

    #expect(layout(roots, style) == ["Waiting: waiting", "Working: working"])
    #expect(SidebarStatus(roots[2]) == .idle)
  }

  @Test func messageAgeIncludesTheCutoffAndIgnoresTranscriptModificationTime() {
    let roots = sessions([("at-cutoff", 9000), ("too-old", 1), ("no-message", 2)])

    for age in SidebarStyle.messageAges {
      let start = now.addingTimeInterval(-Double(age) * 3600)
      let style = SidebarStyle(messageAge: age)
      roots[0].summarizedLastMessageAt = start
      roots[1].summarizedLastMessageAt = start.addingTimeInterval(-1)
      let shown = sidebarLayout(roots, style: style, now: now)

      #expect(shown.sections.flatMap(\.sessions).map(\.id) == ["at-cutoff"])
    }
  }

  @Test func messageAgeKeepsParentsOfRecentSubsessionsAndPinnedSessions() {
    let rows = sessions([("parent", 5), ("child", 10), ("recent-idle", 15), ("old-pinned", 20)])
    rows[0].children = [rows[1], rows[2]]
    rows[1].owner = SessionOwner(pid: 1, status: "busy", entrypoint: nil)
    rows[3].owner = SessionOwner(pid: 2, status: "busy", entrypoint: nil)
    rows[3].isPinned = true
    let style = SidebarStyle(grouping: .status, messageAge: 4)
    let recent = now.addingTimeInterval(-3600)
    let old = now.addingTimeInterval(-5 * 3600)
    for row in rows { row.summarizedLastMessageAt = old }

    rows[1].summarizedLastMessageAt = recent
    rows[2].summarizedLastMessageAt = recent
    let shown = sidebarLayout([rows[0], rows[3]], style: style, now: now)

    #expect(shown.sections.map(\.title) == ["Pinned", "Working"])
    #expect(shown.sections.flatMap(\.sessions).map(\.id) == ["old-pinned", "parent"])
    #expect(shown.children[ObjectIdentifier(rows[0])]?.map(\.id) == ["recent-idle", "child"])
  }

  @Test func messageAgeShowsEverySubsessionOfARecentSession() {
    let rows = sessions([("recent", 5), ("undated", 10), ("old", 15), ("old-parent", 20), ("old-child", 25)])
    rows[0].children = [rows[1], rows[2]]
    rows[3].children = [rows[4]]
    let recent = now.addingTimeInterval(-3600)
    let old = now.addingTimeInterval(-5 * 3600)
    rows[0].summarizedLastMessageAt = recent

    for row in rows.dropFirst(2) { row.summarizedLastMessageAt = old }

    let shown = sidebarLayout([rows[0], rows[3]], style: SidebarStyle(messageAge: 4), now: now)

    #expect(shown.sections.flatMap(\.sessions).map(\.id) == ["recent"])
    #expect(shown.children[ObjectIdentifier(rows[0])]?.map(\.id) == ["old", "undated"])
  }

  @Test func lastMessageDateReadsPastNewerMetadataAndToolTraffic() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jsonl")
    defer { try? FileManager.default.removeItem(at: file) }
    let transcript = [
      #"{"type":"user","timestamp":"2026-11-27T13:00:00Z","cwd":"/tmp/app","message":{"content":"A prompt"}}"#,
      #"{"type":"assistant","timestamp":"2026-11-27T14:00:00Z","message":{"content":[{"type":"text","text":"A reply"}]}}"#,
      #"{"type":"assistant","timestamp":"2026-11-27T15:00:00Z","message":{"content":[{"type":"tool_use"}]}}"#,
      #"{"type":"user","timestamp":"2026-11-27T16:00:00Z","message":{"content":[{"type":"tool_result"}]}}"#,
      #"{"type":"assistant","isSidechain":true,"timestamp":"2026-11-27T17:00:00Z","message":{"content":"A subagent reply"}}"#,
      #"{"type":"custom-title","timestamp":"2026-11-27T18:00:00Z","customTitle":"\#(String(repeating: "x", count: 70_000))"}"#
    ].joined(separator: "\n")
    try Data(transcript.utf8).write(to: file)

    #expect(try TranscriptSummary.read(file)?.lastMessageAt == Date.ISO8601FormatStyle().parse("2026-11-27T14:00:00Z"))
  }

  @Test func queuedHumanMessageUpdatesRecencyInMemory() throws {
    let session = try #require(sessions([("running", 60)]).first)
    let sent = now.addingTimeInterval(-5 * 60)
    let timestamp = sent.formatted(.iso8601)
    let running: JSONValue = ["type": "attachment", "timestamp": .string(timestamp), "attachment": ["type": "queued_command", "humanTurn": true]]
    let metadata: JSONValue = ["type": "attachment", "timestamp": .string(now.formatted(.iso8601)), "attachment": ["type": "queued_command", "humanTurn": false]]

    session.summarizedLastMessageAt = now.addingTimeInterval(-2 * 3600)
    session.transcript.apply(try Message.decode(running, from: running.encoded()))
    session.transcript.apply(try Message.decode(metadata, from: metadata.encoded()))

    #expect(session.lastMessageAt == sent)
    #expect(layout([session], SidebarStyle(messageAge: 1)) == ["-: running"])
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

  @Test func queryMatchesTopicNamesUnderTopics() {
    let rows = sessions([("Fix login", 5), ("Session tokens", 10), ("Write docs", 15)])
    let topics = { (_: [Session]) -> [String: String] in ["Fix login": "Auth", "Session tokens": "Auth", "Write docs": "README"] }
    let shown = { (style: SidebarStyle) in sidebarLayout(rows, style: style, query: "auth", now: now, calendar: calendar, topics: topics).sections.map { "\($0.title ?? "-"): " + $0.sessions.map(\.id).joined(separator: ", ") } }

    #expect(shown(SidebarStyle(grouping: .topics)) == ["Auth: Fix login, Session tokens"])
    #expect(shown(SidebarStyle()).isEmpty)
  }

  @Test func queryIgnoresMessageAge() {
    let rows = sessions([("Fix login", 5), ("Write docs", 10)])
    let style = SidebarStyle(messageAge: 1)
    let old = now.addingTimeInterval(-5 * 3600)

    for row in rows { row.summarizedLastMessageAt = old }

    #expect(sidebarLayout(rows, style: style, now: now).sections.isEmpty)
    #expect(sidebarLayout(rows, style: style, query: "login", now: now).sections.flatMap(\.sessions).map(\.id) == ["Fix login"])
  }

  @Test func stylesRoundTripThroughJSON() throws {
    let style = SidebarStyle(grouping: .status, order: .title, showsPrompt: false, responseLines: 0, showsArchived: true, messageAge: 8)
    let data = try JSONEncoder().encode(style)

    #expect(try JSONDecoder().decode(SidebarStyle.self, from: data) == style)
  }
}
