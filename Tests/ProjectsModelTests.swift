import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore
@testable import TheseusUI

@MainActor
struct ProjectsModelTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  /// A project at `/tmp/<name>` whose sessions are named by their ids, last active `minutes` ago.
  func project(_ name: String, _ entries: [(id: String, minutes: Double)]) -> Project {
    let project = Project(path: URL(filePath: "/tmp/\(name)", directoryHint: .isDirectory))
    project.sessions = entries.map { entry in
      let session = Session(id: entry.id, workingDirectory: project.path, updatedAt: now.addingTimeInterval(-entry.minutes * 60))
      session.appTitle = entry.id
      session.transcriptFile = project.path.appending(path: "\(entry.id).jsonl")
      session.project = project
      return session
    }
    return project
  }

  func rows(_ projects: [ProjectConversations]) -> [String] {
    projects.map { "\($0.project.name): " + $0.sessions.map(\.id).joined(separator: " ") }
  }

  @Test func listsProjectsByNameWithPinnedThenAttentionOrder() {
    let app = project("app", [("idle", 5), ("pinned", 60), ("working", 30), ("waiting", 40)])
    let zeta = project("Zeta", [("z", 1)])
    let beta = project("beta", [("b", 2)])
    app.sessions[1].isPinned = true
    app.sessions[2].owner = SessionOwner(pid: 1, status: "busy", entrypoint: nil)
    app.sessions[3].owner = SessionOwner(pid: 2, status: "waiting", entrypoint: nil)
    let layout = projectsLayout([zeta, app, beta]) { _ in true }

    #expect(rows(layout.projects) == ["app: pinned waiting working idle", "beta: b", "Zeta: z"])
  }

  @Test func groupsOrderByAttentionThenLastActive() {
    let quiet = project("quiet", [("q", 1)])
    let older = project("older", [("o", 90)])
    let unread = project("unread", [("u", 50)])
    let waiting = project("waiting", [("idle", 5), ("w", 70)])
    unread.sessions[0].turnEndedAt = now
    waiting.sessions[1].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)
    let layout = projectsLayout([quiet, older, unread, waiting]) { _ in true }

    #expect(layout.byAttention.map(\.project.name) == ["waiting", "unread", "quiet", "older"])
  }

  @Test func leavesOutArchivedConversationsEmptyProjectsAndMissingFolders() {
    let app = project("app", [("kept", 5), ("archived", 1), ("blank", 2)])
    let archive = project("archive", [("old", 5)])
    let gone = project("gone", [("g", 5)])
    app.sessions[1].isArchived = true
    app.sessions[2].transcriptFile = nil
    archive.sessions[0].isArchived = true
    let layout = projectsLayout([app, archive, gone]) { $0.lastPathComponent != "gone" }

    #expect(rows(layout.projects) == ["app: kept"])
  }

  @Test func nestsSubagentsUnderTheirConversationOldestFirst() {
    let app = project("app", [("parent", 5), ("late", 1), ("early", 3)])
    let parent = app.sessions[0]
    app.sessions[1].createdAt = now
    app.sessions[2].createdAt = now.addingTimeInterval(-600)

    for child in app.sessions.dropFirst() { child.parent = parent }

    parent.children = Array(app.sessions.dropFirst())
    let layout = projectsLayout([app]) { _ in true }

    #expect(rows(layout.projects) == ["app: parent"])
    #expect(layout.children[ObjectIdentifier(parent)]?.map(\.id) == ["early", "late"])
  }

  @Test func talliesWaitingWorkingAndUnread() {
    let app = project("app", [("a", 1), ("b", 2), ("c", 3), ("d", 4), ("e", 5)])
    app.sessions[0].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: nil)
    app.sessions[1].owner = SessionOwner(pid: 2, status: "busy", entrypoint: nil)
    app.sessions[2].owner = SessionOwner(pid: 3, status: "busy", entrypoint: nil)
    app.sessions[3].turnEndedAt = now
    let tally = ConversationTally(app.sessions)
    let counts: [Int] = [tally.waiting, tally.working, tally.unread]

    #expect(counts == [1, 2, 1])
  }
}
