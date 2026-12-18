@testable import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore

@MainActor
struct RecentProjectsTests {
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

  func recent(_ projects: [Project], open: [URL] = [], opened: [String: Date] = [:], missing: Set<String> = []) -> [ProjectEntry] {
    recentProjects(projects, open: open, opened: opened) { !missing.contains($0.lastPathComponent) }
  }

  @Test func openingAWindowCountsAsActivity() {
    let projects = (1...11).map { project("p\($0)", [("s\($0)", Double($0))]) }
    let recent = recent(projects, opened: ["/tmp/p11": now])

    #expect(recent.first?.name == "p11")
    #expect(recent.count == 10)
  }

  @Test func listsTenProjectsNewestFirst() {
    let projects = (1...12).map { project("p\($0)", [("s\($0)", Double($0))]) }

    #expect(recent(projects.reversed()).map(\.name) == (1...10).map { "p\($0)" })
  }

  @Test func leavesOutProjectsWithoutSessionsOrFolders() {
    let projects = [project("gone", [("a", 1)]), project("open", [("b", 2)]), project("empty", []), project("kept", [("c", 3)])]
    let recent = recent(projects, open: [URL(filePath: "/tmp/open")], missing: ["gone", "open"])

    #expect(recent.map(\.name) == ["open", "kept"])
    #expect(recent.map(\.isOpen) == [true, false])
  }

  @Test func historySearchMatchesTitlesAndProjectNames() {
    let app = project("app", [("a", 1), ("b", 2)])
    let lab = project("lab", [("c", 4)])
    app.sessions[1].customTitle = "Fix the Lab build"
    let found = (app.sessions + lab.sessions).filter { matchesHistorySearch($0, "lab") }

    #expect(found.map(\.id) == ["b", "c"])
  }
}
