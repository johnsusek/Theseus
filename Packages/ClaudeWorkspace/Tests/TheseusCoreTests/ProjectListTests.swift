import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore

@MainActor
struct ProjectListTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let scratch = URL(filePath: "/tmp/records/Scratch", directoryHint: .isDirectory)

  /// A project whose sessions have the given states: "waiting", "running", "failed", "unread" or "read".
  func project(_ name: String, _ states: [String], hoursAgo: Double = 0) throws -> Project {
    let project = Project(path: URL(filePath: "/tmp/\(name)", directoryHint: .isDirectory))

    project.sessions = try states.enumerated().map { index, state in
      let session = Session(id: "\(name)-\(index)", workingDirectory: project.path, updatedAt: now.addingTimeInterval(-hoursAgo * 3600))
      session.project = project

      switch state {
      case "waiting": session.owner = SessionOwner(pid: 1, status: "waiting")
      case "running": session.owner = SessionOwner(pid: 1, status: "busy")
      case "failed": session.transcript = try transcript([prompt("Go"), said("No"), ["type": "result", "subtype": "error_during_execution", "is_error": true, "num_turns": 1, "duration_ms": 10, "duration_api_ms": 4]])
      case "unread": session.turnEndedAt = now
      default: break
      }

      return session
    }
    return project
  }

  func folder(_ name: String) -> URL { URL(filePath: "/tmp/\(name)", directoryHint: .isDirectory) }

  @Test func oneMarkPerDistinctStatusInStripOrder() throws {
    let marks = projectMarks(try project("app", ["unread", "running", "read", "failed", "waiting", "unread"]).sessions)

    #expect(marks.marks == [.waiting, .failed, .running, .unread])
    #expect(marks.waiting == 1)
  }

  @Test func twoWaitingAndThreeRunningShowTwoMarks() throws {
    let marks = projectMarks(try project("app", ["waiting", "running", "waiting", "running", "running"]).sessions)

    #expect(marks.marks == [.waiting, .running])
    #expect(marks.waiting == 2)
  }

  @Test func activityIsTheMostUrgentSessionsText() throws {
    let app = try project("app", ["running", "waiting", "unread"])
    let entry = projectEntry(app.path.path, project: app, isOpen: true)

    #expect(!entry.activity.isEmpty)
    #expect(entry.activity == app.sessions[1].activityText)
  }

  @Test func activitySkipsArchivedAndUnmarkedSessions() throws {
    let app = try project("app", ["read", "waiting"])
    app.sessions[1].isArchived = true

    #expect(projectEntry(app.path.path, project: app, isOpen: true).activity == "")
    #expect(projectEntry(folder("lib").path, project: try project("lib", ["read"]), isOpen: true).activity == "")
  }

  @Test func readAndArchivedSessionsDrawNothing() throws {
    let app = try project("app", ["read", "waiting"])
    app.sessions[1].isArchived = true

    #expect(projectMarks(app.sessions).marks.isEmpty)
    #expect(projectMarks(app.sessions).waiting == 0)
  }

  @Test func leavesOutScratch() throws {
    let scratchProject = Project(path: scratch, isScratch: true)
    let projects = [try project("app", ["read"])]

    #expect(entries(projects + [scratchProject], open: [scratch]).map(\.name) == ["app"])
  }

  @Test func needsInputCountsAcrossProjects() throws {
    let projects = [try project("app", ["waiting", "waiting", "running"]), try project("lib", ["waiting", "unread"]), try project("doc", ["read"])]
    let entries = entries(projects).filter { $0.name != "doc" }

    #expect(entries.map { "\($0.name) \($0.waiting)" } == ["app 2", "lib 1"])
    #expect(waitingCount(projects) == 3)
    #expect(entries.map(\.unread) == [0, 1])
  }

  func entries(_ projects: [Project], open: [URL] = [], query: String = "", missing: Set<String> = []) -> [ProjectEntry] {
    projectEntries(projects, open: open, scratch: scratch, query: query) { !missing.contains($0.lastPathComponent) }
  }

  @Test func attentionPutsNeedsInputFirstThenTheNewest() throws {
    let projects = [try project("old", ["read"], hoursAgo: 30), try project("new", ["read"], hoursAgo: 1), try project("asks", ["waiting"], hoursAgo: 50), try project("runs", ["running"], hoursAgo: 40)]
    #expect(entries(projects).map(\.name) == ["asks", "runs", "new", "old"])
  }

  @Test func listsProjectsAndWindowsButNotMissingFolders() throws {
    let projects = [try project("app", ["read"]), try project("gone", ["read"])]
    let listed = entries(projects, open: [folder("shown")], missing: ["gone", "shown"])

    #expect(listed.map(\.name) == ["app", "shown"])
    #expect(listed.map(\.isOpen) == [false, true])
  }

  @Test func filtersByName() throws {
    let projects = [try project("alpha", ["read"], hoursAgo: 1), try project("alphabet", ["read"], hoursAgo: 2)]

    #expect(entries(projects, query: "ALPHAB").map(\.name) == ["alphabet"])
    #expect(entries(projects, query: "zzz").isEmpty)
  }
}
