import Foundation
import Testing
@testable import ClaudeEngine
@testable import ClaudeWorkspace

@MainActor
struct ProjectListTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let scratch = URL(filePath: "/tmp/records/Scratch", directoryHint: .isDirectory)

  /// A project whose sessions have the given states: "waiting", "running", "failed", "unread" or "read".
  func project(_ name: String, _ states: [String]) throws -> Project {
    let project = Project(path: URL(filePath: "/tmp/\(name)", directoryHint: .isDirectory))

    project.sessions = try states.enumerated().map { index, state in
      let session = Session(id: "\(name)-\(index)", workingDirectory: project.path, updatedAt: now)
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

  @Test func readAndArchivedSessionsDrawNothing() throws {
    let app = try project("app", ["read", "waiting"])
    app.sessions[1].isArchived = true

    #expect(projectMarks(app.sessions).marks.isEmpty)
    #expect(projectMarks(app.sessions).waiting == 0)
  }

  @Test func groupsShownAndMarkedByNameThenRecentByRecency() throws {
    let projects = [try project("zeta", ["running"]), try project("Alpha", ["read"]), try project("beta", ["read"]), try project("gamma", ["read"])]
    // Open Recent's URLs come with and without a trailing slash, and the open window's project is among them.
    let recent = [URL(filePath: "/tmp/gamma"), folder("Alpha"), folder("delta"), folder("zeta"), folder("gamma")]
    let listing = projectListing(projects, open: [folder("Alpha")], recent: recent, scratch: scratch)

    #expect(listing.shown.map(\.name) == ["Alpha", "zeta"])
    #expect(listing.recent.map(\.name) == ["gamma", "delta"])
    #expect(listing.recent.map(\.marks) == [[], []])
  }

  @Test func scratchIsNamedScratch() {
    let listing = projectListing([], open: [scratch], recent: [], scratch: scratch)

    #expect(listing.shown.map(\.name) == ["Scratch"])
  }

  @Test func needsInputCountsAcrossProjects() throws {
    let projects = [try project("app", ["waiting", "waiting", "running"]), try project("lib", ["waiting", "unread"]), try project("doc", ["read"])]
    let listing = projectListing(projects, open: [], recent: [], scratch: scratch)

    #expect(listing.shown.map { "\($0.name) \($0.waiting)" } == ["app 2", "lib 1"])
    #expect(waitingCount(projects) == 3)
  }

  @Test func everyItemOfAMenuIsAsWideAsItsWidestStrip() throws {
    let projects = [try project("app", ["waiting", "running"]), try project("lib", ["unread"]), try project("doc", ["read"])]
    let listing = projectListing(projects, open: [folder("doc")], recent: [], scratch: scratch)

    #expect(markSlots(listing.shown + listing.recent) == 2)
    #expect(markSlots(listing.shown.filter { $0.name != "app" }) == 1)
    #expect(markSlots(listing.shown.filter { $0.name == "doc" }) == 0)
  }
}
