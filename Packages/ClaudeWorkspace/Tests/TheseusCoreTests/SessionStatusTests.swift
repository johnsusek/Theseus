import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore

@MainActor
struct SessionStatusTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let project = Project(path: URL(filePath: "/tmp/app", directoryHint: .isDirectory))

  /// Sessions named by their ids, updated `minutes` ago.
  func sessions(_ entries: [(id: String, minutes: Double)]) -> [Session] {
    entries.map { entry in
      let session = Session(id: entry.id, workingDirectory: project.path, updatedAt: now.addingTimeInterval(-entry.minutes * 60))
      session.appTitle = entry.id
      session.transcriptFile = project.path.appending(path: "\(entry.id).jsonl")
      session.project = project
      return session
    }
  }

  @Test func archivedSessionsListOnlyWhenAsked() {
    let all = sessions([("a", 1), ("b", 2)])
    all[1].isArchived = true

    #expect(all.filter { listsSession($0, archived: false) }.map(\.id) == ["a"])
    #expect(all.filter { listsSession($0, archived: true) }.map(\.id) == ["a", "b"])
  }

  @Test func moveToFolderTakesOneFreeScratchSession() {
    let scratch = Project(path: URL(filePath: "/tmp/Scratch", directoryHint: .isDirectory), isScratch: true)
    let all = sessions([("a", 1), ("b", 2), ("c", 3)])
    all.forEach { $0.project = scratch }

    #expect(canMoveToFolder([all[0]]))
    #expect(!canMoveToFolder([]))
    #expect(!canMoveToFolder([all[0], all[1]]))
    #expect(!canMoveToFolder(sessions([("d", 1)])))

    all[1].parent = all[0]
    all[0].children = [all[1]]
    #expect(!canMoveToFolder([all[0]]))
    #expect(!canMoveToFolder([all[1]]))

    all[2].owner = SessionOwner(pid: 1, status: "idle", entrypoint: "cli")
    #expect(!canMoveToFolder([all[2]]))
    #expect(areScratch(all))
    #expect(!areScratch(all + sessions([("d", 1)])))
  }

  @Test func blankConversationsStayOut() throws {
    let blank = sessions([("a", 1)])[0]
    blank.transcriptFile = nil

    #expect(!listsSession(blank, archived: true))
    blank.transcript = try transcript([prompt("Go")])
    #expect(listsSession(blank, archived: true))
  }

  @Test func historyGroupsByDay() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    // 2027-01-15 08:00 UTC, so 3 and 6 hours ago are today and 10 hours ago is yesterday.
    let days = sessionsByDay(sessions([("a", 3 * 60), ("b", 6 * 60), ("c", 10 * 60), ("d", 40 * 60)]), calendar: calendar)

    #expect(days.map { $0.sessions.map(\.id) } == [["a", "b"], ["c"], ["d"]])
    #expect(days.map { dayTitle($0.day, now: now, calendar: calendar) }.prefix(2) == ["Today", "Yesterday"])
  }

  @Test func failedLastTurnReadsAsFailed() throws {
    let all = sessions([("a", 10), ("b", 20)])
    all[1].transcript = try transcript([prompt("Go"), said("No"), ["type": "result", "subtype": "error_during_execution", "is_error": true, "num_turns": 1, "duration_ms": 10, "duration_api_ms": 4]])

    #expect(all.map(\.rowStatus) == [.closed, .failed])
  }

  @Test func rowTitleIsTheFirstLine() {
    let session = Session(id: "s", workingDirectory: URL(filePath: "/tmp"), updatedAt: now)

    #expect(session.rowTitle == "New Conversation")
    session.lastPrompt = "  Fix the loader\nand the tests"
    #expect(session.rowTitle == "Fix the loader")
    session.lastPrompt = "```\nwhy does it print -2 1/4\n```"
    #expect(session.rowTitle == "why does it print -2 1/4")
  }

  /// A prompt reads in a list without the wrappers the transcript leaves out or draws on its own.
  @Test func promptLinesDropWrappers() {
    #expect("<fork-boilerplate>\nYou are a fork.\n</fork-boilerplate>\n\nYour directive: Add a flag.".promptLines == ["Add a flag."])
    #expect("<bash-input>ls missing</bash-input><bash-stdout></bash-stdout><bash-stderr>ls: missing: No such file</bash-stderr>".promptLines == ["ls missing"])
    #expect("<bash-stdout>3 passed</bash-stdout><bash-stderr></bash-stderr><bash-exit-code>0</bash-exit-code>".promptLines == ["3 passed"])
    #expect("Is @[Plan the release] done?".promptLines == ["Is @Plan the release done?"])
  }

  @Test func updatedReadsLikeFinder() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!

    #expect(updatedText(now.addingTimeInterval(-20), now: now, calendar: calendar) == "Now")
    #expect(updatedText(now.addingTimeInterval(-12 * 60), now: now, calendar: calendar) == "12 min ago")
    #expect(updatedText(now.addingTimeInterval(-26 * 3600), now: now, calendar: calendar) == "Yesterday")
  }
}
