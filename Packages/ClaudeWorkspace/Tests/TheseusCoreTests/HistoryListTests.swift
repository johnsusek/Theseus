@testable import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore

@MainActor
struct HistoryListTests {
  /// 2027-01-15 08:00 UTC.
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
  }

  /// A project whose sessions are named by their ids and were last active `hours` ago.
  func project(_ name: String, _ entries: [(id: String, hours: Double)]) -> Project {
    let project = Project(path: URL(filePath: "/tmp/\(name)", directoryHint: .isDirectory))

    project.sessions = entries.map { entry in
      let session = Session(id: entry.id, workingDirectory: project.path, updatedAt: now.addingTimeInterval(-entry.hours * 3600))
      session.transcriptFile = project.path.appending(path: "\(entry.id).jsonl")
      session.project = project
      return session
    }
    return project
  }

  func listing(_ projects: [Project], open: [URL] = [], missing: Set<String> = []) -> HistoryListing {
    historyListing(projects, open: open, now: now, calendar: calendar) { !missing.contains($0.lastPathComponent) }
  }

  @Test func listsTheNewestSessionsOfEveryProjectThenTheDaysBefore() {
    let app = project("app", (1...22).map { ("a\($0)", Double($0) / 60) })
    // 3 hours ago is today, 10 is yesterday, 6 days is the first day of the week listed and 8 days is before it.
    let lab = project("lab", [("x", 3), ("y", 10), ("z", 6 * 24), ("old", 8 * 24)])
    let listing = listing([lab, app])

    #expect(listing.recent.map(\.id) == (1...20).map { "a\($0)" })
    #expect(listing.days.map { $0.sessions.map(\.id) } == [["a21", "a22", "x"], ["y"], ["z"]])
    #expect(listing.days.map { historyDayTitle($0.day, now: now, calendar: calendar) }.prefix(2) == ["Earlier Today", "Yesterday"])
  }

  @Test func leavesOutArchivedAndStartingSessions() {
    let app = project("app", [("a", 1), ("archived", 2), ("starting", 3)])
    app.sessions[1].isArchived = true
    app.sessions[2].transcriptFile = nil

    #expect(listing([app]).recent.map(\.id) == ["a"])
  }

  @Test func listsTenProjectsNewestFirst() {
    let projects = (1...12).map { project("p\($0)", [("s\($0)", Double($0))]) }

    #expect(listing(projects.reversed()).projects.map(\.name) == (1...10).map { "p\($0)" })
  }

  @Test func leavesOutProjectsWithoutSessionsOrFolders() {
    let projects = [project("gone", [("a", 1)]), project("open", [("b", 2)]), project("empty", []), project("kept", [("c", 3)])]
    let listing = listing(projects, open: [URL(filePath: "/tmp/open")], missing: ["gone", "open"])

    #expect(listing.projects.map(\.name) == ["open", "kept"])
    #expect(listing.projects.map(\.isOpen) == [true, false])
  }

  @Test func listsScratchSessionsButNotScratch() {
    let scratch = project("Scratch", [("s", 1)])
    let scratchProject = Project(path: scratch.path, isScratch: true)
    scratchProject.sessions = scratch.sessions
    let listing = listing([scratchProject, project("app", [("a", 2)])], open: [scratch.path])

    #expect(listing.projects.map(\.name) == ["app"])
    #expect(listing.recent.map(\.id) == ["s", "a"])
  }

  @Test func searchMatchesTitlesAndProjectNamesNewestFirst() {
    let app = project("app", [("a", 1), ("b", 2), ("archived", 3)])
    let lab = project("lab", [("c", 4), ("d", 5)])
    app.sessions[1].customTitle = "Fix the Lab build"
    app.sessions[2].customTitle = "Lab notes"
    app.sessions[2].isArchived = true
    let found = historySearch([lab, app], search: "lab") { $0.project?.path.lastPathComponent ?? "" }

    #expect(found.map(\.id) == ["b", "c", "d"])
  }
}
