import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

struct PromptKindTests {
  @Test func plainPromptsHoldNothing() {
    let plain = PromptKind("Fix the footer")
    #expect(plain.shell == nil && plain.shownShell == nil && plain.notices.isEmpty)
    // A notice that names no task tells nothing about one.
    #expect(PromptKind("<task-notification>done</task-notification>").notices.isEmpty)
  }

  @Test func aCommandRunFromTheAppIsAShellRun() throws {
    let text = "<bash-input>ls &amp; pwd</bash-input><bash-stdout>a.txt</bash-stdout><bash-stderr></bash-stderr><bash-exit-code>2</bash-exit-code>"
    let run = try #require(ShellRun(prompt: text))

    #expect(PromptKind(text).shell == run)
    #expect(PromptKind(text).shownShell == run)
    #expect(run.command == "ls & pwd")
    #expect(run.output == "a.txt\nExit code 2")
    #expect(PromptKind("<bash-stdout>3 passed</bash-stdout>").notices.isEmpty)
  }

  @Test func theShownCommandIsReadWithoutNotesForClaude() throws {
    let wrapped = PromptKind("<system-reminder>Note.</system-reminder><bash-input>ls</bash-input><bash-stdout>a<system-reminder>Note.</system-reminder>b</bash-stdout>")

    #expect(wrapped.shell == nil)
    #expect(wrapped.shownShell?.command == "ls")
    #expect(wrapped.shownShell?.output == "ab")
    #expect(PromptKind("<bash-input>ls</bash-input><bash-stdout>a<system-reminder>Note.</system-reminder>b</bash-stdout>").shell?.output == "a<system-reminder>Note.</system-reminder>b")
  }

  @Test func eachTaskNoticeIsReadWithItsFields() {
    let first = "<task-notification>\n<task-id>a1</task-id>\n<tool-use-id>t-a1</tool-use-id>\n<status>completed</status>\n<summary>Agent \"Scan\" finished</summary>\n<result>\n  Found two files.\n</result>\n<usage><duration_ms>240934</duration_ms></usage>\n<worktree><worktreePath>/tmp/w</worktreePath><worktreeBranch>worktree-agent-a1</worktreeBranch></worktree>\n</task-notification>"
    let second = "<task-notification><task-id>b2</task-id><status>failed</status><summary>Background command failed</summary></task-notification>"
    let notices = PromptKind("Two things ended.\n" + first + "\n" + second + "\n<task-notification><summary>No id</summary></task-notification>").notices

    #expect(notices.map(\.taskId) == ["a1", "b2"])
    #expect(notices[0].status == "completed")
    #expect(notices[0].summary == "Agent \"Scan\" finished")
    #expect(notices[0].report == "Found two files.")
    #expect(notices[0].duration == .milliseconds(240_934))
    #expect(notices[0].worktreeBranch == "worktree-agent-a1")
    #expect(notices[0].worktreePath == "/tmp/w")
    #expect(notices[1].report.isEmpty && notices[1].duration == nil && notices[1].worktreePath == nil)
  }

  @Test func theTranscriptReadsEveryUserMessageAndKeepsEachPromptsKind() throws {
    var transcript = Transcript()
    let notice = "<task-notification><task-id>x1</task-id><status>completed</status><summary>Done</summary></task-notification>"
    let frames: [JSONValue] = [
      ["type": "user", "isReplay": true, "uuid": "u1", "message": ["content": "<bash-input>ls</bash-input><bash-stdout>a</bash-stdout>"], "parent_tool_use_id": nil],
      ["type": "assistant", "uuid": "a1", "message": ["id": "m", "model": "x", "content": [["type": "text", "text": "Listed."]]], "parent_tool_use_id": nil],
      ["type": "user", "isReplay": true, "uuid": "u2", "turnOrigin": "task_notification", "message": ["content": .string(notice)], "parent_tool_use_id": nil],
      // A user line that is not an echoed prompt adds nothing to the turn, but its notices are still read.
      ["type": "user", "uuid": "u3", "message": ["content": .string(notice)], "parent_tool_use_id": nil]
    ]
    let read = try frames.map { try transcript.apply(Message.decode($0, from: $0.encoded())) }

    #expect(read[0] == PromptKind("<bash-input>ls</bash-input><bash-stdout>a</bash-stdout>"))
    #expect(read[1] == nil)
    #expect(read[2]?.notices.map(\.taskId) == ["x1"])
    #expect(read[3]?.notices.map(\.taskId) == ["x1"])
    #expect(transcript.turns[0].promptKind == read[0])
    #expect(transcript.turns[0].items.map(\.messageId) == ["a1", "u2"])
    guard case .prompt(_, _, _, let kind) = transcript.turns[0].items[1].content else { return }

    #expect(kind == read[2])
  }
}
