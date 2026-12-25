import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
import TestSupport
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

    #expect(all.map(\.activityState) == [.idle, .idle])
    #expect(all.map { RowStatus($0.state) } == [.closed, .failed])
  }

  @Test func ownedSessionActivityFollowsTheOwner() {
    let all = sessions([("waiting", 5), ("working", 10), ("idle", 15)])
    all[0].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: "cli")
    all[1].owner = SessionOwner(pid: 2, status: "busy", entrypoint: "cli")
    all[2].owner = SessionOwner(pid: 3, status: "idle", entrypoint: "claude-desktop")

    #expect(all.map(\.activityState) == [.waiting, .working, .idle])
    #expect(all.map { RowStatus($0.state) } == [.waiting, .running, .finished])
    #expect(!all[0].activityText.isEmpty)
    #expect(all[2].activityText.isEmpty)
  }

  @Test func everyStatusComesFromTheState() throws {
    let all = sessions([("closed", 1), ("failed", 2), ("open", 3), ("busy", 4)])
    all[1].transcript = try transcript([prompt("Go"), said("No"), ["type": "result", "subtype": "error_during_execution", "is_error": true, "num_turns": 1, "duration_ms": 10, "duration_api_ms": 4]])
    all[2].owner = SessionOwner(pid: 1, status: "idle", entrypoint: "cli")
    all[2].turnEndedAt = now
    all[3].owner = SessionOwner(pid: 2, status: "busy", entrypoint: "cli")
    let states = all.map(\.state)

    #expect(states.map(\.isFailed) == [false, true, false, false])
    #expect(states.map(\.isOpen) == [false, false, true, true])
    #expect(states.map(RowStatus.init) == [.closed, .failed, .finished, .running])
    #expect(states.map(StatusMark.init) == [nil, .failed, .unread, .running])
    #expect(states.map(\.needsAttention) == [false, false, true, false])

    all[2].isArchived = true
    #expect(!all[2].state.needsAttention)
    #expect(StatusMark(all[2].state) == .unread)
  }

  @Test func attentionSummaryCountsTheSessionsItsFilterPicks() async throws {
    let all = sessions([("waiting", 1), ("unread", 2), ("archived", 3)])
    all[0].owner = SessionOwner(pid: 1, status: "waiting", entrypoint: "cli")
    all[1].turnEndedAt = now
    all[2].turnEndedAt = now
    all[2].isArchived = true
    let summary = AttentionSummary { all.filter { !$0.isArchived } }

    #expect(summary.sessions.map(\.id) == ["waiting", "unread"])
    #expect(summary.counts.marks == [.waiting: 1, .unread: 1])
    #expect(summary.counts.needingAttention == 2)

    all[0].owner = SessionOwner(pid: 1, status: "busy", entrypoint: "cli")
    all[2].isArchived = false
    let deadline = ContinuousClock.now + .seconds(5)

    while summary.sessions.count < 3 || summary.counts[.running] == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }

    #expect(summary.sessions.map(\.id) == ["waiting", "unread", "archived"])
    #expect(summary.counts.marks == [.running: 1, .unread: 2])
    #expect(summary.counts.needingAttention == 2)
  }

  @Test func ownerWaitingCountsInTheSidebarAndToolsBeforeTheConversationReadsItsTurn() throws {
    let owned = sessions([("waiting", 5)])[0]
    owned.owner = SessionOwner(pid: 1, status: "waiting", entrypoint: "cli")
    owned.unloadedHistory = (firstPrompt: "Go", lastStatus: .running, lastStartedAt: now)

    #expect(owned.activityState == .waiting)
    #expect(owned.activityState.isBusy)
    #expect(!owned.shouldStayAwake)
    #expect(!owned.isBusyInConversation)

    owned.transcript = try transcript([prompt("Go")])
    #expect(owned.isBusyInConversation)

    owned.transcript = try transcript([prompt("Go"), said("Stopped"), ["type": "result", "subtype": "success", "is_error": false, "num_turns": 1, "duration_ms": 10, "duration_api_ms": 4]])
    #expect(!owned.isBusyInConversation)
    #expect(owned.activityState.isBusy)
  }

  @Test func activeAgentKeepsAwakeWhenItsOwnersTurnHasEnded() {
    let pair = sessions([("root", 5), ("agent", 3)])
    let root = pair[0]
    let agent = pair[1]
    root.owner = SessionOwner(pid: 1, status: "idle", entrypoint: "cli")
    agent.parent = root
    agent.agent = SessionAgent(toolUseId: "call", type: nil, isFinished: false)

    #expect(root.activityState == .idle)
    #expect(!root.shouldStayAwake)
    #expect(agent.activityState == .working)
    #expect(agent.activityState != .waiting)
    #expect(agent.isBusyInConversation)
    #expect(agent.activityState.isBusy)
    #expect(agent.shouldStayAwake)

    agent.agent = SessionAgent(toolUseId: "call", type: nil, isFinished: true)
    #expect(!agent.shouldStayAwake)
  }

  @Test func workingMarkCountsAgentsBeforeTheTaskList() throws {
    let session = sessions([("a", 1)])[0]
    session.owner = SessionOwner(pid: 1, status: "busy", entrypoint: "cli")
    session.transcript = try transcript([prompt("Go")])
    #expect(SessionMark(session) == .streaming)

    let plan: JSONValue = ["items": [["content": "Read", "status": "completed"], ["content": "Write", "status": "in_progress"], ["content": "Test", "status": "pending"]]]
    let planned = [prompt("Go"), call("p1", "mcp__ccd_turn__update_plan", plan), returned("p1", "Plan shown")]
    session.transcript = try transcript(planned)
    #expect(SessionMark(session) == .tasks(done: 1, total: 3))
    #expect(SessionMark(session)?.fraction == 1.0 / 3)

    let launch = { (id: String) in [call(id, "Agent", ["description": "Scan"]), returned(id, "launched", output: ["status": "async_launched", "agentId": .string("x" + id)])] }
    let launched = planned + launch("a1") + launch("a2")
    session.transcript = try transcript(launched)
    #expect(SessionMark(session) == .agents(done: 0, total: 2))

    let first: JSONValue = ["type": "system", "subtype": "task_notification", "task_id": "xa1", "tool_use_id": "a1", "status": "completed"]
    session.transcript = try transcript(launched + [first])
    #expect(SessionMark(session) == .agents(done: 1, total: 2))
    #expect(SessionMark(session)?.status == .running)

    session.owner = SessionOwner(pid: 1, status: "waiting", entrypoint: "cli")
    #expect(SessionMark(session) == .waiting)
  }

  @Test func finishedTaskListReadsAsStreaming() throws {
    let session = sessions([("a", 1)])[0]
    session.owner = SessionOwner(pid: 1, status: "busy", entrypoint: "cli")
    let plan: JSONValue = ["items": [["content": "Read", "status": "completed"]]]
    session.transcript = try transcript([prompt("Go"), call("p1", "mcp__ccd_turn__update_plan", plan), returned("p1", "Plan shown")])

    #expect(SessionMark(session) == .streaming)
    session.owner = nil
    #expect(SessionMark(session) == nil)
  }

  @Test func badgesNameWhatWasLeftSetWhileAProcessIsUp() throws {
    let session = sessions([("a", 1)])[0]
    let wakeup = now.addingTimeInterval(600)
    session.tail = TurnTail(wakeup: wakeup)
    #expect(session.badges(now: now) == [])

    session.owner = SessionOwner(pid: 1, status: "idle", entrypoint: "cli")
    #expect(session.badges(now: now) == [.wakeup(wakeup)])
    #expect(session.badges(now: now.addingTimeInterval(900)) == [])

    let next = now.addingTimeInterval(300)
    let create = { (id: String, recurring: Bool) in
      [call(id, "CronCreate", ["cron": "*/5 * * * *", "recurring": .bool(recurring), "prompt": "Check"]), returned(id, "Scheduled", output: ["id": .string("job" + id), "recurring": .bool(recurring), "nextFireAt": .number(next.timeIntervalSince1970 * 1000)])]
    }
    let created = [prompt("Go")] + create("c1", false) + create("c2", true)
    session.transcript = try transcript(created)
    #expect(session.badges(now: now) == [.wakeup(next), .loop(next: next)])
    #expect(session.badges(now: now.addingTimeInterval(400)) == [.wakeup(wakeup), .loop(next: nil)])

    session.transcript = try transcript(created + [call("d1", "CronDelete", ["id": "jobc2"]), returned("d1", "Deleted")])
    #expect(session.badges(now: now) == [.wakeup(next)])
  }

  @Test func localPermissionWaitCountsAsActivity() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let projects = root.appending(path: "projects")
    try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "ClaudeWorkspaceTests/Fixtures/fake_claude.py")
    let installation = ClaudeInstallation(executable: fixture, searchPath: "/usr/bin:/bin")
    let workspace = Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: projects, sessionsDirectory: root.appending(path: "sessions"), desktopSessionsDirectory: root.appending(path: "desktop"), installation: installation, customModels: ModelServerCatalog.inside(root))
    try await workspace.reload()
    let session = try await workspace.start(in: root)
    let live = try #require(session.live)

    try await live.send("permission")
    let deadline = ContinuousClock.now + .seconds(5)

    while live.pendingPermissions.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }

    #expect(live.state == .requiresAction)
    #expect(session.activityState == .waiting)
    #expect(session.isBusyInConversation)
    #expect(session.activityState.isBusy)
    #expect(session.shouldStayAwake)

    await live.close()
    #expect(live.state == .idle)
    #expect(live.pendingPermissions.isEmpty)
    #expect(live.exit != nil)
    #expect(!session.shouldStayAwake)
  }

  @Test func closeReturnsAfterAProcessFailsToLaunch() async {
    let session = sessions([("missing", 1)])[0]
    var options = SessionOptions(workingDirectory: FileManager.default.temporaryDirectory)
    options.installation = ClaudeInstallation(executable: options.workingDirectory.appending(path: UUID().uuidString), searchPath: "/usr/bin:/bin")
    let live = LiveSession(options: options, session: session, hostServers: [], onPlanUsage: { _, _ in }, saveSettings: { _, _ in }, saveTurnEnd: { _ in })
    await #expect(throws: (any Error).self) { try await live.start() }

    await live.close()
    #expect(live.state == .idle)
    #expect(live.exit?.failure != nil)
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

  @Test func agentMarkCountsTheAgentsStillRunning() throws {
    let session = sessions([("a", 1)])[0]
    let launch = { (id: String) in [call(id, "Agent", ["description": "Scan"]), returned(id, "launched", output: ["status": "async_launched", "agentId": .string("x" + id)])] }
    session.owner = SessionOwner(pid: 1, status: "busy", entrypoint: "cli")
    let first: JSONValue = ["type": "system", "subtype": "task_notification", "task_id": "xa1", "tool_use_id": "a1", "status": "completed"]
    session.transcript = try transcript([prompt("Go")] + launch("a1") + launch("a2") + launch("a3") + [first])
    #expect(SessionMark(session) == .agents(done: 1, total: 3))
    #expect(SessionMark(session)?.fraction == nil)
  }
}
