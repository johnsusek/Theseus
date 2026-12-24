@testable import ClaudeWorkspace
@testable import ConversationKit
import Foundation
import Testing

@MainActor
struct HistorySearchTests {
  /// 2027-01-15 08:00 UTC.
  let now = Date(timeIntervalSince1970: 1_800_000_000)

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

  @Test func historySearchMatchesTitlesAndProjectNames() {
    let app = project("app", [("a", 1), ("b", 2)])
    let lab = project("lab", [("c", 4)])
    app.sessions[1].customTitle = "Fix the Lab build"
    let found = (app.sessions + lab.sessions).filter { matchesHistorySearch($0, "lab") }

    #expect(found.map(\.id) == ["b", "c"])
  }
}
