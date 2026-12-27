import ClaudeEngine
import Foundation
import Synchronization
import Testing
@testable import ClaudeWorkspace

@MainActor
struct WorkspaceTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "claude-workspace-\(UUID().uuidString)")
  var projectsDirectory: URL { root.appending(path: "projects") }
  var recordsDirectory: URL { root.appending(path: "records") }
  var sessionsDirectory: URL { root.appending(path: "sessions") }
  var desktopDirectory: URL { root.appending(path: "desktop") }

  /// A conversation's reference to a model on the one server `withServer` has.
  let customModel = CustomModelRef(serverId: UUID(), modelId: "qwen/qwen3.8-27b")
  var withServer: ModelServers { ModelServers(servers: [customModel.serverId]) }

  func makeWorkspace(summaryCache: URL? = nil, customModels: any CustomModelSource = ModelServers()) throws -> Workspace {
    let script = try #require(Bundle.module.url(forResource: "fake_claude", withExtension: "py", subdirectory: "Fixtures"))
    return Workspace(recordsDirectory: recordsDirectory, projectsDirectory: projectsDirectory, sessionsDirectory: sessionsDirectory, desktopSessionsDirectory: desktopDirectory, globalConfig: globalConfig, installation: ClaudeInstallation(executable: script, searchPath: "/usr/bin:/bin"), summaryCache: summaryCache, customModels: customModels)
  }

  var globalConfig: URL { root.appending(path: "claude.json") }

  /// Writes a transcript whose lines are the given frames, modified `age` seconds ago.
  func writeTranscript(_ id: String, folder: String, lines: [JSONValue], age: TimeInterval) throws {
    let directory = projectsDirectory.appending(path: folder)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "\(id).jsonl")
    let text = try lines.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
    try text.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-age)], ofItemAtPath: file.path)
  }

  func message(cwd: String, branch: String = "main") -> JSONValue {
    ["type": "user", "cwd": .string(cwd), "gitBranch": .string(branch), "timestamp": "2026-11-20T19:28:36.261Z", "message": ["role": "user", "content": "hi"]]
  }

  func until(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
    #expect(condition())
  }

  @Test func scansProjectsTitlesAndWorktrees() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [["type": "queue-operation", "operation": "enqueue"], message(cwd: "/tmp/repo"), ["type": "last-prompt", "lastPrompt": "Fix it"], ["type": "custom-title", "customTitle": "Old"], ["type": "custom-title", "customTitle": "Bug fix"]], age: 60)
    try writeTranscript("b", folder: "-tmp-repo--claude-worktrees-feat", lines: [message(cwd: "/tmp/repo/.claude/worktrees/feat", branch: "feat"), ["type": "last-prompt", "lastPrompt": "Add feature"]], age: 10)
    try writeTranscript("c", folder: "-tmp-empty", lines: [["type": "queue-operation", "operation": "enqueue"]], age: 5)
    try writeTranscript("d", folder: "-tmp-other", lines: [message(cwd: "/tmp/other")], age: 120)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let repo = try #require(workspace.projects.first { $0.name == "repo" })
    let a = try #require(workspace.session("a"))
    let b = try #require(workspace.session("b"))

    #expect(Set(workspace.projects.map(\.name)) == ["repo", "other"])
    #expect(Set(repo.sessions.map(\.id)) == ["b", "a"])
    #expect(a.title == "Bug fix")
    #expect(a.gitBranch == "main")
    #expect(abs((a.createdAt?.timeIntervalSince1970 ?? 0) - 1_795_202_916.261) < 0.001)
    #expect(a.worktree == nil)
    #expect(b.title == "Add feature")
    #expect(b.worktree == "feat")
    #expect(b.project === repo)
    #expect(workspace.session("c") == nil)
    #expect(workspace.unreadable.isEmpty)
  }

  @Test func removingAProjectDiscardsItsTranscriptsConfigAndFolders() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 60)
    try writeTranscript("b", folder: "-tmp-repo--claude-worktrees-feat", lines: [message(cwd: "/tmp/repo/.claude/worktrees/feat")], age: 50)
    try writeTranscript("x", folder: "-tmp-shared", lines: [message(cwd: "/tmp/repo")], age: 40)
    try writeTranscript("y", folder: "-tmp-shared", lines: [message(cwd: "/tmp/other")], age: 30)
    try FileManager.default.createDirectory(at: projectsDirectory.appending(path: "-tmp-shared/x/subagents"), withIntermediateDirectories: true)
    try Data(#"{"projects": {"/tmp/repo": {"a": 1}, "/tmp/other": {}, "/tmp/repo/.claude/worktrees/feat": {}}, "theme": "dark"}"#.utf8).write(to: globalConfig)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let repo = try #require(workspace.projects.first { $0.name == "repo" })
    try workspace.createFolder(in: repo, named: "Bugs")

    try await workspace.remove(repo) { try FileManager.default.removeItem(at: $0) }

    let left = try FileManager.default.contentsOfDirectory(atPath: projectsDirectory.path).sorted()
    #expect(left == ["-tmp-shared"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: projectsDirectory.appending(path: "-tmp-shared").path) == ["y.jsonl"])
    #expect(String(decoding: try Data(contentsOf: globalConfig), as: UTF8.self) == #"{"projects": {"/tmp/other": {}}, "theme": "dark"}"#)
    #expect(workspace.projects.map(\.name) == ["other"])
    #expect(workspace.session("x") == nil)
  }

  @Test func invalidatesPersistedSummariesWhenTheTranscriptOrTitleChanges() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let transcript = projectsDirectory.appending(path: "-tmp-repo/session.jsonl")
    let title = TranscriptSummary.titleFile(for: transcript)
    try writeTranscript("session", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 20)
    try FileManager.default.createDirectory(at: title.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(#"{"customTitle":"Before"}"#.utf8).write(to: title)

    let cache = root.appending(path: "cache.plist")
    let original = try makeWorkspace(summaryCache: cache)
    try await original.reload()
    #expect(original.session("session")?.customTitle == "Before")

    let oldEntry = try #require(TranscriptSummaryCache.load(cache).values.first)
    let oldTitle = try #require(oldEntry.stamp.title)
    try Data(#"{"customTitle":"Edited"}"#.utf8).write(to: title, options: .atomic)
    try FileManager.default.setAttributes([.modificationDate: oldTitle.modified], ofItemAtPath: title.path)

    let renamed = try makeWorkspace(summaryCache: cache)
    try await renamed.reload()
    #expect(renamed.session("session")?.customTitle == "Edited")

    try writeTranscript("session", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), ["type": "last-prompt", "lastPrompt": "A new prompt"]], age: 10)
    let updated = try makeWorkspace(summaryCache: cache)
    try await updated.reload()
    #expect(updated.session("session")?.lastPrompt == "A new prompt")

    try FileManager.default.removeItem(at: transcript)
    try await updated.reload()
    #expect(updated.session("session") == nil)
    #expect(TranscriptSummaryCache.load(cache).isEmpty)
  }

  @Test func closingIsTheLastRecapElseTheLastReply() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    func reply(_ content: JSONValue, sidechain: Bool = false) -> JSONValue {
      ["type": "assistant", "isSidechain": .bool(sidechain), "message": ["id": "m", "model": "claude", "role": "assistant", "content": content]]
    }
    let wrapUp: JSONValue = ["type": "tool_use", "id": "t", "name": "mcp__ccd_turn__wrap_up", "input": ["recap": "Fixed the login test."]]
    let asking: JSONValue = ["type": "tool_use", "id": "t", "name": "mcp__theseus__wrap_up", "input": ["recap": "Added the flag.", "ask": "Commit it?", "actions": ["Commit", "Not Now"]]]
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), reply([["type": "text", "text": "Looking."], wrapUp]), reply([["type": "text", "text": "Also renamed a file."]])], age: 10)
    try writeTranscript("b", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), reply([["type": "text", "text": "It is **42**."]]), reply([["type": "text", "text": "Agent notes."]], sidechain: true)], age: 20)
    try writeTranscript("c", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 30)
    let stoppedPrompt: JSONValue = ["type": "user", "turnPosition": 1, "message": ["role": "user", "content": "Create hunt.txt"]]
    try writeTranscript("d", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), reply([["type": "text", "text": "Four files."]]), stoppedPrompt], age: 40)
    try writeTranscript("e", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), reply([asking]), reply([["type": "text", "text": "Done."]])], age: 50)

    let workspace = try makeWorkspace()
    try await workspace.reload()

    #expect(workspace.session("a")?.closing == "Fixed the login test.")
    #expect(workspace.session("a")?.ask == nil)
    #expect(workspace.session("e")?.closing == "Added the flag.")
    #expect(workspace.session("e")?.ask?.ask == "Commit it?")
    #expect(workspace.session("e")?.ask?.actions == ["Commit", "Not Now"])
    #expect(workspace.session("b")?.closing == "It is **42**.")
    #expect(workspace.session("c")?.closing == nil)
    #expect(workspace.session("d")?.closing == nil)
  }

  @Test func tailReadsWakeups() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    func prompt(_ text: String, _ position: Int) -> JSONValue { ["type": "user", "turnPosition": .number(Double(position)), "cwd": "/tmp/repo", "message": ["role": "user", "content": .string(text)]] }
    func reply(_ text: String, cached: Double) -> JSONValue {
      ["type": "assistant", "message": ["id": "m", "model": "claude-test", "role": "assistant", "content": [["type": "text", "text": .string(text)]], "usage": ["input_tokens": 10, "cache_read_input_tokens": .number(cached), "cache_creation_input_tokens": 5]]]
    }
    func result(_ output: JSONValue) -> JSONValue { ["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t", "content": "Done"]]], "toolUseResult": output] }
    let interruption: JSONValue = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": "[Request interrupted by user]"]]]]
    let failure: JSONValue = ["type": "assistant", "isApiErrorMessage": true, "error": "server_error", "message": ["id": "e", "model": "<synthetic>", "role": "assistant", "content": [["type": "text", "text": "API Error: 500"]]]]
    let scheduled = result(["scheduledFor": 1_784_737_560_000, "clampedDelaySeconds": 60, "wasClamped": false])
    let ended = result(["scheduledFor": 0, "clampedDelaySeconds": 0, "stopped": true])
    try writeTranscript("a", folder: "-tmp-repo", lines: [prompt("Go", 1), reply("Working.", cached: 900), interruption], age: 0)
    try writeTranscript("b", folder: "-tmp-repo", lines: [prompt("Go", 1), reply("Working.", cached: 900), failure], age: 0)
    try writeTranscript("c", folder: "-tmp-repo", lines: [prompt("Go", 1), reply("Looping.", cached: 1200), scheduled, result("plain text"), reply("Waiting.", cached: 1500)], age: 0)
    try writeTranscript("d", folder: "-tmp-repo", lines: [prompt("Go", 1), reply("Looping.", cached: 100), scheduled, interruption, prompt("Again", 2), ended, reply("Done.", cached: 200)], age: 0)

    func tail(_ id: String) throws -> TurnTail { try #require(try TranscriptSummary.read(projectsDirectory.appending(path: "-tmp-repo/\(id).jsonl"))).tail }
    #expect(try tail("a") == TurnTail())
    #expect(try tail("b") == TurnTail())
    #expect(try tail("c") == TurnTail(wakeup: Date(timeIntervalSince1970: 1_784_737_560)))
    #expect(try tail("d") == TurnTail())
  }

  @Test func longLastReplyKeepsTheLastPromptAndClosing() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    func prompt(_ text: String, _ position: Int) -> JSONValue { ["type": "user", "turnPosition": .number(Double(position)), "cwd": "/tmp/repo", "message": ["role": "user", "content": .string(text)]] }
    func reply(_ text: String) -> JSONValue { ["type": "assistant", "message": ["id": "m", "model": "claude", "role": "assistant", "content": [["type": "text", "text": .string(text)]]]] }
    let long = String(repeating: "x", count: 72_000)
    try writeTranscript("a", folder: "-tmp-repo", lines: [prompt("First", 1), reply("One."), ["type": "last-prompt", "lastPrompt": "First"], prompt("Second", 2), ["type": "last-prompt", "lastPrompt": "Second"], reply(long)], age: 0)

    let summary = try #require(try TranscriptSummary.read(projectsDirectory.appending(path: "-tmp-repo/a.jsonl")))
    #expect(summary.lastPrompt == "Second")
    #expect(summary.closing == long)
  }

  @Test func historyLoadsOnceAndCanBeRetried() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    let file = try #require(session.transcriptFile)
    try (String(contentsOf: file, encoding: .utf8) + #"{"type":"assistant","message":"not an object"}"# + "\n").write(to: file, atomically: true, encoding: .utf8)

    await #expect(throws: (any Error).self) { try await workspace.loadHistory(session) }

    try writeTranscript("a", folder: "-tmp-repo", lines: [["type": "user", "uuid": "u1", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Go"]]], age: 0)
    let first = Task { try await workspace.loadHistory(session) }
    let second = Task { try await workspace.loadHistory(session) }
    try await first.value
    try await second.value
    #expect(session.transcript.turns.map { $0.prompt?.text } == ["Go"])

    // Once read, the history is not read again.
    try writeTranscript("a", folder: "-tmp-repo", lines: [], age: 0)
    try await workspace.loadHistory(session)
    #expect(session.transcript.turns.count == 1)
  }

  @Test func releasesHiddenHistoryAndReloadsItOnReturn() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let prompt: JSONValue = ["type": "user", "uuid": "prompt", "cwd": "/tmp/repo", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Remember this"]]
    try writeTranscript("session", folder: "-tmp-repo", lines: [prompt], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("session"))
    try await workspace.loadHistory(session)
    await workspace.releaseHistory(session)

    #expect(session.transcript.messages.isEmpty)
    #expect(session.firstPrompt == "Remember this")
    #expect(session.lastTurnStatus == .ended)

    workspace.retainHistory(session)
    try await workspace.loadHistory(session)

    #expect(session.transcript.messages.compactMap(\.uuid) == ["prompt"])
  }

  @Test func keepsOnlyTheLastHiddenHistoryForQuickSwitching() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let fixture = message(cwd: "/tmp/repo")
    try writeTranscript("first", folder: "-tmp-repo", lines: [fixture], age: 0)
    try writeTranscript("second", folder: "-tmp-repo", lines: [fixture], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let first = try #require(workspace.session("first"))
    let second = try #require(workspace.session("second"))
    try await workspace.loadHistory(first)
    try await workspace.loadHistory(second)
    let revision = first.transcriptRevision

    workspace.deferHistoryRelease(first)
    workspace.retainHistory(first)
    try await workspace.loadHistory(first)
    #expect(first.transcriptRevision == revision)

    workspace.deferHistoryRelease(first)
    workspace.deferHistoryRelease(second)
    try await until { first.transcript.messages.isEmpty }
    #expect(!second.transcript.messages.isEmpty)

    await workspace.releaseHistory(second)
    #expect(second.transcript.messages.isEmpty)
  }

  @Test func concurrentOpensShareOneInitializedProcess() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("resume", folder: "-tmp-repo", lines: [message(cwd: root.path)], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("resume"))

    async let first = workspace.open(session)
    async let second = workspace.open(session)
    let (firstLive, secondLive) = try await (first, second)

    #expect(firstLive === secondLive)
    #expect(firstLive.initializeInfo != nil)
    await firstLive.close()
  }

  @Test func readsLiveRegistrationsIndependently() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    let entries = [
      "live.json": #"{"pid":\#(getpid()),"sessionId":"live","entrypoint":"cli"}"#,
      "stale.json": #"{"pid":\#(getpid()),"sessionId":"stale","startedAt":1000}"#,
      "dead.json": #"{"pid":2147483647,"sessionId":"dead"}"#,
      "invalid.json": #"{"pid":0,"sessionId":"invalid"}"#,
      "partial.json": #"{"pid":"#
    ]

    for (file, entry) in entries { try entry.write(to: sessionsDirectory.appending(path: file), atomically: true, encoding: .utf8) }

    let registrations = await SessionRegistration.read(in: sessionsDirectory)
    #expect(registrations.map(\.sessionId) == ["live"])
    #expect(registrations.first?.owner == SessionOwner(pid: getpid(), status: "idle", entrypoint: "cli"))
  }

  @Test func followsASessionAnotherProcessHasOpen() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let prompt: JSONValue = ["type": "user", "uuid": "u1", "cwd": "/tmp/repo", "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Go"]]
    let reply: JSONValue = ["type": "assistant", "uuid": "a1", "message": ["id": "m1", "role": "assistant", "model": "claude", "content": [["type": "text", "text": "Done"]]]]
    try writeTranscript("a", folder: "-tmp-repo", lines: [prompt], age: 0)

    // A registration whose process is gone does not count.
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    try #"{"pid":999999,"sessionId":"a","status":"busy"}"#.write(to: sessionsDirectory.appending(path: "999999.json"), atomically: true, encoding: .utf8)
    let registration = sessionsDirectory.appending(path: "\(getpid()).json")

    func register(_ status: String) throws {
      try #"{"pid":\#(getpid()),"sessionId":"a","status":"\#(status)","entrypoint":"cli"}"#.write(to: registration, atomically: true, encoding: .utf8)
    }

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    await workspace.readOwners()
    #expect(session.owner == nil)

    try register("busy")
    await workspace.readOwners()
    try await workspace.loadHistory(session)
    #expect(session.owner == SessionOwner(pid: getpid(), status: "busy", entrypoint: "cli"))
    #expect(session.transcript.turns.map(\.status) == [.running])
    await #expect(throws: EngineError.openElsewhere(pid: getpid())) { try await workspace.open(session) }

    try writeTranscript("a", folder: "-tmp-repo", lines: [prompt, reply], age: 0)
    await workspace.readOwners()
    #expect(session.transcript.turns.first?.items.count == 1)
    #expect(session.transcript.turns.map(\.status) == [.running])

    try register("idle")
    await workspace.readOwners()
    #expect(session.transcript.turns.map(\.status) == [.ended])

    try FileManager.default.removeItem(at: registration)
    await workspace.readOwners()
    #expect(session.owner == nil)
  }

  @Test func addsASessionAnotherProcessStarts() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 60)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    try #"{"pid":\#(getpid()),"sessionId":"b","status":"idle"}"#.write(to: sessionsDirectory.appending(path: "\(getpid()).json"), atomically: true, encoding: .utf8)

    // Registered before its first message, so there is no transcript to show yet.
    await workspace.readOwners()
    #expect(workspace.session("b") == nil)

    try writeTranscript("b", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    await workspace.readOwners()
    let session = try #require(workspace.session("b"))
    #expect(Set(workspace.projects.first?.sessions.map(\.id) ?? []) == ["b", "a"])
    #expect(session.owner?.pid == getpid())
  }

  /// Writes a subagent of the session `sessionId` in `folder`, with its meta, modified `age` seconds ago.
  func writeAgent(_ id: String, of sessionId: String, folder: String, lines: [JSONValue], meta: String, age: TimeInterval) throws {
    let directory = projectsDirectory.appending(path: "\(folder)/\(sessionId)/subagents")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "agent-\(id).jsonl")
    try (lines.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    try meta.write(to: directory.appending(path: "agent-\(id).meta.json"), atomically: true, encoding: .utf8)

    for path in [file.path, directory.appending(path: "agent-\(id).meta.json").path] {
      try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-age)], ofItemAtPath: path)
    }
  }

  @Test func subagentsNestUnderTheirSessionAndReadFromIt() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let call: JSONValue = ["type": "assistant", "uuid": "m1", "timestamp": "2026-12-03T10:00:01.000Z", "message": ["id": "m1", "role": "assistant", "model": "claude", "content": [["type": "tool_use", "id": "call-1", "name": "Agent", "input": ["description": "Scan", "prompt": "Scan it", "subagent_type": "Explore"]]]]]
    let done: JSONValue = ["type": "user", "uuid": "u2", "toolUseResult": ["status": "completed", "agentId": "a1"], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "call-1", "content": "Two files"]]]]
    let reply: JSONValue = ["type": "assistant", "uuid": "x2", "isSidechain": true, "message": ["id": "x2", "role": "assistant", "model": "claude", "content": [["type": "text", "text": "Two files."]]]]
    try writeTranscript("s", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), call, done], age: 60)
    try writeAgent("a1", of: "s", folder: "-tmp-repo", lines: [["type": "user", "uuid": "x1", "isSidechain": true, "cwd": "/tmp/repo", "message": ["role": "user", "content": "Scan it"]], reply], meta: #"{"agentType":"Explore","description":"Scan","toolUseId":"call-1","spawnDepth":1,"finished":true}"#, age: 30)
    // An agent whose meta names no Agent call has no place in the list.
    try writeAgent("old", of: "s", folder: "-tmp-repo", lines: [["type": "user", "isSidechain": true, "cwd": "/tmp/repo", "message": ["role": "user", "content": "Old"]]], meta: #"{"agentType":"Explore"}"#, age: 30)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("s"))
    let agent = try #require(workspace.session("agent-a1"))

    #expect(workspace.session("agent-old") == nil)
    #expect(session.children.map(\.id) == ["agent-a1"])
    #expect(agent.parent === session)
    #expect(agent.agent == SessionAgent(toolUseId: "call-1", type: "Explore", isFinished: true))
    #expect(agent.title == "Scan")
    #expect(agent.lastPrompt == "Scan it")
    #expect(agent.closing == "Two files.")
    #expect(!agent.isAgentRunning)

    try await workspace.loadHistory(agent)
    #expect(agent.transcript.turns.map { $0.prompt?.text } == ["Scan it"])
    #expect(agent.agentTask?.status == .completed)

    // The parent stays read while its agent is on screen.
    await workspace.releaseHistory(session)
    #expect(!session.transcript.turns.isEmpty)
    await workspace.releaseHistory(agent)
    #expect(agent.transcript.turns.isEmpty)
    #expect(session.transcript.turns.isEmpty)
  }

  @Test func subagentRecordsSurviveReadErrorsButArePrunedAfterDeletion() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let folder = "-tmp-repo"
    let parent = "s"
    let metadata = #"{"toolUseId":"call-1","description":"Original"}"#
    let prompt: JSONValue = ["type": "user", "uuid": "agent-prompt", "isSidechain": true, "cwd": "/tmp/repo", "message": ["role": "user", "content": "Scan"]]
    try writeTranscript(parent, folder: folder, lines: [message(cwd: "/tmp/repo")], age: 60)
    try writeAgent("saved", of: parent, folder: folder, lines: [prompt], meta: metadata, age: 30)
    let directory = projectsDirectory.appending(path: "\(folder)/\(parent)/subagents")
    let sidecar = directory.appending(path: "agent-saved.meta.json")
    let workspace = try makeWorkspace()
    try await workspace.reload()
    let agent = try #require(workspace.session("agent-saved"))
    try workspace.rename(agent, to: "Mine")
    try workspace.setPinned(agent, true)
    let records = try Data(contentsOf: workspace.recordsURL)

    try Data("malformed".utf8).write(to: sidecar)
    try await workspace.reload()
    #expect(workspace.unreadable.map(\.lastPathComponent) == [sidecar.lastPathComponent])
    #expect(try Data(contentsOf: workspace.recordsURL) == records)

    try Data(metadata.utf8).write(to: sidecar)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: directory.path)
    try await workspace.reload()
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
    #expect(workspace.unreadable.map(\.lastPathComponent) == [directory.lastPathComponent])
    #expect(try Data(contentsOf: workspace.recordsURL) == records)

    try await workspace.reload()
    #expect(workspace.session("agent-saved")?.title == "Mine")
    #expect(workspace.session("agent-saved")?.isPinned == true)
    try FileManager.default.removeItem(at: directory.appending(path: "agent-saved.jsonl"))
    try await workspace.reload()
    #expect(workspace.session("agent-saved") == nil)
    #expect(!String(decoding: try Data(contentsOf: workspace.recordsURL), as: UTF8.self).contains("agent-saved"))
  }

  @Test func openAgentHistoryRefreshesForItsOwnTreeAndStatus() throws {
    let directory = URL(filePath: "/tmp/repo")
    let parent = Session(id: "parent", workingDirectory: directory, updatedAt: .now)
    let primary = Session(id: "agent-primary", workingDirectory: directory, updatedAt: .now)
    let sibling = Session(id: "agent-sibling", workingDirectory: directory, updatedAt: .now)
    primary.agent = SessionAgent(toolUseId: "primary", type: nil, isFinished: false)
    sibling.agent = SessionAgent(toolUseId: "sibling", type: nil, isFinished: false)
    primary.historyLoad = Task {}
    sibling.historyLoad = Task {}
    parent.children = [primary, sibling]

    func agentCall(_ id: String) -> JSONValue { ["type": "tool_use", "id": .string(id), "name": "Agent", "input": ["prompt": .string(id)]] }

    func assistant(_ content: [JSONValue], replyingTo agent: String? = nil) throws -> Message {
      let frame: JSONValue = ["type": "assistant", "parent_tool_use_id": agent.map(JSONValue.string) ?? .null, "message": ["id": .string(UUID().uuidString), "role": "assistant", "model": "claude", "content": .array(content)]]
      return try frame.decode(Message.self)
    }

    parent.transcript.apply(try assistant([agentCall("primary"), agentCall("sibling")]))
    let revisions = (primary.transcriptRevision, sibling.transcriptRevision)
    #expect(primary.transcript.turns.first?.prompt?.text == "primary")

    let prose: JSONValue = ["type": "text", "text": "A response"]
    parent.transcript.apply(try assistant([prose]))
    parent.transcript.apply(try assistant([prose], replyingTo: "sibling"))
    #expect(primary.transcriptRevision == revisions.0)
    #expect(sibling.transcriptRevision > revisions.1)

    parent.transcript.apply(try assistant([agentCall("nested")], replyingTo: "primary"))
    let beforeReply = primary.transcriptRevision
    parent.transcript.apply(try assistant([prose], replyingTo: "nested"))
    #expect(primary.transcriptRevision > beforeReply)
    #expect(primary.transcript.task("nested")?.messages.count == 1)

    let result: JSONValue = ["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "primary", "content": "Done"]]]]
    parent.transcript.apply(try result.decode(Message.self))
    #expect(primary.transcript.turns.first?.status == .ended)
  }

  @Test func nestedAgentFindsItsNewCallerAfterTheCachedLocationChanges() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let prompt = message(cwd: "/tmp/repo")
    let call: JSONValue = ["type": "assistant", "message": ["role": "assistant", "content": [["type": "tool_use", "id": "nested-call", "name": "Agent", "input": [:]]]]]
    let nestedMeta = #"{"toolUseId":"nested-call","spawnDepth":2}"#
    try writeTranscript("session", folder: "-tmp-repo", lines: [prompt], age: 90)
    try writeAgent("first", of: "session", folder: "-tmp-repo", lines: [prompt, call], meta: #"{"toolUseId":"first-call"}"#, age: 60)
    try writeAgent("second", of: "session", folder: "-tmp-repo", lines: [prompt], meta: #"{"toolUseId":"second-call"}"#, age: 60)
    try writeAgent("nested", of: "session", folder: "-tmp-repo", lines: [prompt], meta: nestedMeta, age: 60)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let nested = try #require(workspace.session("agent-nested"))
    #expect(nested.parent?.id == "agent-first")

    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    try #"{"pid":\#(getpid()),"sessionId":"session","status":"busy"}"#.write(to: sessionsDirectory.appending(path: "\(getpid()).json"), atomically: true, encoding: .utf8)
    try writeAgent("nested", of: "session", folder: "-tmp-repo", lines: [prompt, prompt], meta: nestedMeta, age: 30)
    await workspace.readOwners()
    #expect(nested.parent?.id == "agent-first")

    try writeAgent("first", of: "session", folder: "-tmp-repo", lines: [prompt], meta: #"{"toolUseId":"first-call"}"#, age: 0)
    try writeAgent("second", of: "session", folder: "-tmp-repo", lines: [prompt, call], meta: #"{"toolUseId":"second-call"}"#, age: 0)
    try writeAgent("nested", of: "session", folder: "-tmp-repo", lines: [prompt, prompt, prompt], meta: nestedMeta, age: 0)
    await workspace.readOwners()
    #expect(nested.parent?.id == "agent-second")
  }

  @Test func subagentOfAnOpenSessionAppearsAndFinishesRead() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let prompt: JSONValue = ["type": "user", "isSidechain": true, "cwd": "/tmp/repo", "message": ["role": "user", "content": "Scan it"]]
    try writeTranscript("s", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 60)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    try #"{"pid":\#(getpid()),"sessionId":"s","status":"busy"}"#.write(to: sessionsDirectory.appending(path: "\(getpid()).json"), atomically: true, encoding: .utf8)

    try writeAgent("a1", of: "s", folder: "-tmp-repo", lines: [prompt], meta: #"{"description":"Scan","toolUseId":"call-1","spawnDepth":1}"#, age: 10)
    await workspace.readOwners()
    let agent = try #require(workspace.session("agent-a1"))
    #expect(agent.parent?.id == "s")
    #expect(agent.isAgentRunning)
    #expect(!agent.isUnread)

    // A write that only updates the agent leaves the session lists alone.
    let refiled = Mutex(false)
    withObservationTracking { _ = workspace.projects; _ = workspace.session("s")?.children } onChange: { refiled.withLock { $0 = true } }
    try writeAgent("a1", of: "s", folder: "-tmp-repo", lines: [prompt], meta: #"{"description":"Scan","toolUseId":"call-1","spawnDepth":1,"finished":true}"#, age: 0)
    await workspace.readOwners()
    #expect(!agent.isAgentRunning)
    #expect(!agent.isUnread)
    #expect(!refiled.withLock { $0 })
  }

  @Test func agentsAreReadOnceMoreAfterTheirProcessLeaves() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let prompt: JSONValue = ["type": "user", "isSidechain": true, "cwd": "/tmp/repo", "message": ["role": "user", "content": "Scan it"]]
    try writeTranscript("s", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 60)
    try writeAgent("a1", of: "s", folder: "-tmp-repo", lines: [prompt], meta: #"{"description":"Scan","toolUseId":"call-1","spawnDepth":1}"#, age: 20)
    let registration = sessionsDirectory.appending(path: "\(getpid()).json")
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    try #"{"pid":\#(getpid()),"sessionId":"s","status":"busy"}"#.write(to: registration, atomically: true, encoding: .utf8)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    await workspace.readOwners()
    let agent = try #require(workspace.session("agent-a1"))
    #expect(agent.agent?.isFinished == false)

    // The CLI marks its last agent finished as it exits.
    try writeAgent("a1", of: "s", folder: "-tmp-repo", lines: [prompt], meta: #"{"description":"Scan","toolUseId":"call-1","spawnDepth":1,"finished":true}"#, age: 10)
    try FileManager.default.removeItem(at: registration)
    await workspace.readOwners()
    #expect(agent.agent?.isFinished == true)

    try writeAgent("a1", of: "s", folder: "-tmp-repo", lines: [prompt], meta: #"{"description":"Later","toolUseId":"call-1","spawnDepth":1,"finished":true}"#, age: 0)
    await workspace.readOwners()
    #expect(agent.title == "Scan")
  }

  /// Writes a desktop app session file; times are seconds before now.
  func writeDesktop(_ id: String, focused: TimeInterval?, turnEnded: TimeInterval?, spawnedFrom: String? = nil) throws {
    let folder = desktopDirectory.appending(path: "account/org")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let now = Date.now.timeIntervalSince1970 * 1000
    var entry: [String: JSONValue] = ["sessionId": .string("local_\(id)"), "cliSessionId": .string(id)]
    if let focused { entry["lastFocusedAt"] = .number(now - focused * 1000) }
    if let turnEnded { entry["lastTurnEdgeAt"] = .number(now - turnEnded * 1000) }
    if let spawnedFrom { entry["spawnedFrom"] = ["sessionId": .string("local_\(spawnedFrom)"), "sideSession": true] }
    try JSONEncoder().encode(JSONValue.object(entry)).write(to: folder.appending(path: "local_\(id).json"))
  }

  @Test func unreadFollowsTheDesktopAppAndThisApp() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    for id in ["watched", "left", "never", "shown", "local"] {
      try writeTranscript(id, folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    }

    // "watched" ended while on screen, then "left" was focused, ended later, and "shown" took over before that.
    try writeDesktop("watched", focused: 100, turnEnded: 90)
    try writeDesktop("left", focused: 80, turnEnded: 50)
    try writeDesktop("shown", focused: 60, turnEnded: 10)
    try writeDesktop("never", focused: nil, turnEnded: 30)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    await workspace.readDesktop(appIsRunning: true)
    let unread = { (id: String) in workspace.session(id)?.isUnread }

    #expect(unread("watched") == false)
    #expect(unread("left") == true)
    #expect(unread("never") == true)
    #expect(unread("shown") == false)
    #expect(unread("local") == false)

    let left = try #require(workspace.session("left"))
    try workspace.markRead(left)
    #expect(!left.isUnread)

    let reloaded = try makeWorkspace()
    try await reloaded.reload()
    await reloaded.readDesktop(appIsRunning: true)
    #expect(reloaded.session("left")?.isUnread == false)
    #expect(reloaded.session("never")?.isUnread == true)
  }

  @Test func theLastShownSessionCountsAsSeenOnlyWhileTheDesktopAppRuns() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("shown", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeDesktop("shown", focused: 60, turnEnded: 10)
    let file = desktopDirectory.appending(path: "account/org/local_shown.json")
    try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-30)], ofItemAtPath: file.path)
    try Data().write(to: desktopDirectory.appending(path: "account/.DS_Store"))

    let workspace = try makeWorkspace()
    try await workspace.reload()
    await workspace.readDesktop(appIsRunning: true)
    #expect(workspace.session("shown")?.isUnread == false)

    await workspace.readDesktop(appIsRunning: false)
    #expect(workspace.session("shown")?.isUnread == true)
  }

  @Test func desktopSubsessionsNestUnderTheirParent() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("main", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 10)
    try writeTranscript("side", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeTranscript("other", folder: "-tmp-other", lines: [message(cwd: "/tmp/other")], age: 0)
    try writeDesktop("main", focused: nil, turnEnded: nil)
    try writeDesktop("side", focused: nil, turnEnded: nil, spawnedFrom: "main")
    try writeDesktop("other", focused: nil, turnEnded: nil, spawnedFrom: "main")

    let workspace = try makeWorkspace()
    try await workspace.reload()
    #expect(workspace.session("side")?.parent == nil)

    await workspace.readDesktop(appIsRunning: true)
    let main = try #require(workspace.session("main"))
    let repo = try #require(main.project)
    let other = try #require(workspace.session("other")?.project)

    #expect(workspace.session("side")?.parent === main)
    #expect(Set(main.children.map(\.id)) == ["side", "other"])
    #expect(repo.rootSessions.map(\.id) == ["main"])
    // A subsession in another folder still lists at the top of its own project.
    #expect(other.rootSessions.map(\.id) == ["other"])
  }

  @Test func cyclicDesktopParentsLeaveSessionsVisible() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("main", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeTranscript("side", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeDesktop("main", focused: nil, turnEnded: nil, spawnedFrom: "side")
    try writeDesktop("side", focused: nil, turnEnded: nil, spawnedFrom: "main")

    let workspace = try makeWorkspace()
    try await workspace.reload()
    await workspace.readDesktop(appIsRunning: true)

    let project = try #require(workspace.projects.first)
    #expect(Set(project.rootSessions.map(\.id)) == ["main", "side"])
    #expect(project.sessions.allSatisfy { $0.children.isEmpty })
  }

  @Test func scratchFoldersShareOneProject() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-x-scratch-2026-11-26-0b4522", lines: [message(cwd: "/x/scratch-workspaces/0dd2/66ea/scratch-2026-11-26-0b4522")], age: 10)
    try writeTranscript("b", folder: "-y-scratch-2026-11-06-eeaecd", lines: [message(cwd: "/y/scratch-2026-11-06-eeaecd")], age: 0)
    try writeTranscript("c", folder: "-tmp-scratch-pad", lines: [message(cwd: "/tmp/scratch-pad")], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let scratch = try #require(workspace.projects.first { $0.path == workspace.scratchDirectory })

    #expect(scratch.name == "Scratch")
    #expect(Set(scratch.sessions.map(\.id)) == ["b", "a"])
    #expect(workspace.session("c")?.project !== scratch)

    let started = try await workspace.start(in: workspace.scratchDirectory)

    #expect(started.workingDirectory.standardizedFileURL == workspace.scratchDirectory)
    #expect(FileManager.default.fileExists(atPath: workspace.scratchDirectory.path))
    #expect(started.project === scratch)

    try await workspace.close(started)
  }

  @Test func recordsSurviveReload() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo"), ["type": "custom-title", "customTitle": "From CLI"]], age: 0)

    let first = try makeWorkspace()
    try await first.reload()
    let session = try #require(first.session("a"))
    try first.rename(session, to: "Mine")
    try first.setArchived(session, true)
    try first.setPinned(session, true)

    let second = try makeWorkspace()
    try await second.reload()
    let reloaded = try #require(second.session("a"))

    #expect(reloaded.title == "Mine")
    #expect(reloaded.isArchived)
    #expect(reloaded.isPinned)
    try second.rename(reloaded, to: nil)
    try second.setPinned(reloaded, false)
    #expect(reloaded.title == "From CLI")

    let third = try makeWorkspace()
    try await third.reload()
    #expect(third.session("a")?.isPinned == false)
  }

  @Test func nestingUnderAConversationSurvivesReloadAndCanBeUndone() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeTranscript("b", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)

    let first = try makeWorkspace()
    try await first.reload()
    let parent = try #require(first.session("a"))
    let child = try #require(first.session("b"))
    try first.setPinned(child, true)
    try first.setParent(parent, for: [child])
    #expect(child.parent === parent)
    #expect(parent.children.map(\.id) == ["b"])
    #expect(!child.isPinned)
    #expect(parent.project?.rootSessions.map(\.id) == ["a"])

    let second = try makeWorkspace()
    try await second.reload()
    let reloaded = try #require(second.session("b"))
    #expect(reloaded.parent?.id == "a")

    try second.setParent(nil, for: [reloaded])
    #expect(reloaded.parent == nil)
    #expect(second.session("a")?.children.isEmpty == true)
  }

  @Test func foldersSurviveReloadAndDeletingOneUnfilesItsSessions() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeTranscript("b", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)

    let first = try makeWorkspace()
    try await first.reload()
    let project = try #require(first.session("a")?.project)
    let docs = try first.createFolder(in: project, named: "Docs")
    let bugs = try first.createFolder(in: project, named: "Bugs")
    try first.renameFolder(bugs.id, in: project, to: "Fixes")
    try first.setFolder(docs.id, for: [try #require(first.session("a")), try #require(first.session("b"))])

    let second = try makeWorkspace()
    try await second.reload()
    let reloaded = try #require(second.session("a")?.project)
    #expect(reloaded.folders.map(\.name) == ["Docs", "Fixes"])
    #expect(second.session("b")?.folderId == docs.id)

    try second.deleteFolder(docs.id, in: reloaded)
    #expect(reloaded.folders.map(\.name) == ["Fixes"])
    #expect(second.session("a")?.folderId == nil)

    let third = try makeWorkspace()
    try await third.reload()
    #expect(third.session("b")?.folderId == nil)
    #expect(third.session("b")?.project?.folders.map(\.id) == [bugs.id])
  }

  @Test func recordsSurviveAFolderThatFailsToList() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    let folder = projectsDirectory.appending(path: "-tmp-repo")

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    try workspace.rename(session, to: "Mine")
    try workspace.setPinned(session, true)

    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
    try await workspace.reload()
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    #expect(workspace.unreadable.map(\.lastPathComponent) == ["-tmp-repo"])

    let restored = try makeWorkspace()
    try await restored.reload()
    let reloaded = try #require(restored.session("a"))
    #expect(reloaded.title == "Mine")
    #expect(reloaded.isPinned)
    #expect(restored.unreadable.isEmpty)
  }

  @Test func unreadableRecordsAreNeverOverwritten() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try FileManager.default.createDirectory(at: recordsDirectory, withIntermediateDirectories: true)
    let recordsURL = recordsDirectory.appending(path: "records.json")
    let original = Data(#"{"a": {"isPinned": true, "isArchived": false}, "b": {"isPinned": "yes", "isArchived": false}}"#.utf8)
    try original.write(to: recordsURL)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    #expect(workspace.recordsError != nil)

    #expect(throws: (any Error).self) { try workspace.rename(session, to: "Mine") }
    #expect(try Data(contentsOf: recordsURL) == original)
  }

  @Test func failedRenameNeverReachesDiskLater() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeTranscript("b", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let first = try #require(workspace.session("a"))
    let second = try #require(workspace.session("b"))

    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data().write(to: recordsDirectory)
    #expect(throws: (any Error).self) { try workspace.rename(first, to: "Mine") }
    #expect(first.appTitle == nil)

    try FileManager.default.removeItem(at: recordsDirectory)
    try workspace.setPinned(second, true)

    let reloaded = try makeWorkspace()
    try await reloaded.reload()
    #expect(reloaded.session("a")?.appTitle == nil)
    #expect(reloaded.session("b")?.isPinned == true)
  }

  @Test func discoversATranscriptNoProcessRegistered() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try writeTranscript("a", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    await workspace.discoverTranscripts()
    try writeTranscript("b", folder: "-tmp-repo", lines: [message(cwd: "/tmp/repo")], age: 0)
    try writeTranscript("c", folder: "-tmp-other", lines: [message(cwd: "/tmp/other")], age: 0)
    await workspace.readOwners()
    #expect(workspace.session("b") == nil)

    await workspace.discoverTranscripts()
    #expect(workspace.session("b") != nil)
    #expect(Set(workspace.projects.flatMap(\.sessions).map(\.id)) == ["a", "b", "c"])
  }

  @Test func subsessionLinksToParentAndRuns() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("parent", folder: "-repo", lines: [message(cwd: repo.path)], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let parent = try #require(workspace.session("parent"))
    let child = try await workspace.start(in: repo, parent: parent)
    let live = try #require(child.live)

    #expect(child.parent === parent)
    #expect(parent.children.map(\.id) == [child.id])
    #expect(parent.project?.sessions.count == 2)
    #expect(parent.project?.rootSessions.map(\.id) == ["parent"])

    try await live.send("hello")
    try await until { child.transcript.turns.first?.status == .completed }
    #expect(child.transcript.turns.first?.result?.result == "echo: hello")

    // The child's transcript appears once the CLI writes it; the link comes back from records.
    try writeTranscript(child.id, folder: "-repo", lines: [message(cwd: repo.path)], age: 0)
    #expect(child.transcriptFile == nil)
    await workspace.readOwners()
    #expect(child.transcriptFile?.lastPathComponent == "\(child.id).jsonl")
    let fresh = try makeWorkspace()
    try await fresh.reload()
    #expect(fresh.session(child.id)?.parent?.id == "parent")

    await live.close()
    try await until { !live.isRunning }
  }

  @Test func aStoppedSessionWaitsForTheUsersNextPrompt() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    let session = try await makeWorkspace().start(in: repo)
    let live = try #require(session.live)

    try await live.interrupt()
    #expect(!session.isStoppedByUser)

    try await live.send("echoed permission")
    try await until { live.state == .requiresAction }
    #expect(!session.isStoppedByUser)
    try await live.interrupt()
    #expect(session.isStoppedByUser)

    // A turn the user did not start leaves the stop in force.
    try await live.send("echoed peer", initiator: .dispatch)
    try await until { session.transcript.turns.last?.status == .completed || session.transcript.turns.last?.result != nil }
    #expect(session.isStoppedByUser)

    try await live.send("echoed go on")
    try await until { !session.isStoppedByUser }

    await live.close()
  }

  @Test func openLoadsHistoryThenAppendsLiveTurns() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("a", folder: "-repo", lines: [
      ["type": "user", "cwd": .string(repo.path), "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Earlier"]],
      ["type": "assistant", "message": ["id": "m1", "model": "claude-test", "role": "assistant", "content": [["type": "text", "text": "Earlier reply"]]]]
    ], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    let live = try await workspace.open(session)

    #expect(session.transcript.turns.map(\.status) == [.ended])
    #expect(!session.isUnread)
    try await live.send("again")
    try await until { session.transcript.turns.last?.status == .completed }
    #expect(session.transcript.turns.count == 2)
    #expect(session.transcript.turns.first?.prompt?.text == "Earlier")
    #expect(session.isUnread)
    try workspace.markRead(session)
    #expect(!session.isUnread)

    try await live.send("once more")
    try await until { session.transcript.turns.count == 3 && session.transcript.turns.last?.status == .completed }
    #expect(session.isUnread)
    try workspace.setArchived(session, true)
    #expect(!session.isUnread)

    await live.close()
  }

  @Test func forksASessionStartedHereAndAForkThatHasNotSent() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)
    let workspace = try makeWorkspace()
    try await workspace.reload()
    let source = try await workspace.start(in: repo)
    // The CLI has written the transcript, which no scan has found yet.
    try writeTranscript(source.id, folder: "-repo", lines: [
      ["type": "user", "uuid": "p1", "cwd": .string(repo.path), "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "First"]],
      ["type": "assistant", "uuid": "a1", "message": ["id": "m1", "model": "claude-test", "role": "assistant", "content": [["type": "text", "text": "One"]]]],
      ["type": "user", "uuid": "p2", "turnPosition": ["turnIndex": 2], "turnOrigin": "human", "message": ["role": "user", "content": "Second"]],
      ["type": "assistant", "uuid": "a2", "message": ["id": "m2", "model": "claude-test", "role": "assistant", "content": [["type": "text", "text": "Two"]]]]
    ], age: 0)
    #expect(source.transcriptFile == nil)

    let fork = try await workspace.fork(source, at: "a2")
    #expect(fork.transcript.turns.compactMap(\.prompt?.text) == ["First", "Second"])

    // The fork writes no transcript of its own before its first prompt, so a fork of it reads its source's.
    let edit = try await workspace.fork(fork, at: "a1")
    #expect(edit.transcript.turns.compactMap(\.prompt?.text) == ["First"])
    #expect(!source.isFork && fork.isFork && edit.isFork)

    for session in [source, fork, edit] { await session.live?.close() }
  }

  @Test func onlyNewProcessesNeedLaunchAuthorization() async throws {
    struct Denied: Error {}

    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo", directoryHint: .isDirectory)
    let worktree = repo.appending(path: ".claude/worktrees/probe", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
    try writeTranscript("old", folder: "-repo-probe", lines: [
      ["type": "user", "uuid": "question", "cwd": .string(worktree.path), "message": ["role": "user", "content": "First"]],
      ["type": "assistant", "uuid": "answer", "message": ["id": "reply", "model": "claude-test", "role": "assistant", "content": [["type": "text", "text": "Answer"]]]]
    ], age: 0)
    let workspace = try makeWorkspace()
    try await workspace.reload()
    let source = try #require(workspace.session("old"))
    let existing = try await workspace.start(in: repo)
    let live = try #require(existing.live)
    var checked: [String] = []
    workspace.authorizeLaunch = { directory in
      checked.append(directory.path)
      throw Denied()
    }

    await #expect(throws: Denied.self) { try await workspace.open(source) }
    await #expect(throws: Denied.self) { try await workspace.fork(source, at: "answer") }
    await #expect(throws: Denied.self) {
      try await workspace.start(in: repo) { $0.workingDirectory = worktree }
    }
    #expect(source.live == nil)
    #expect(workspace.projects.flatMap(\.sessions).count == 2)
    #expect(try await workspace.open(existing) === live)
    let scratch = try await workspace.start(in: workspace.scratchDirectory)
    #expect(checked == Array(repeating: worktree.resolvingSymlinksInPath().path, count: 3))
    try await workspace.close(existing)
    try await workspace.close(scratch)
  }

  @Test func unreadableFolderFileSurvivesReloadAndFolderEdits() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try writeTranscript("old", folder: "-repo", lines: [message(cwd: repo.path)], age: 0)
    let workspace = try makeWorkspace()
    let project = workspace.project(at: repo)
    let original = try workspace.createFolder(in: project, named: "Existing")
    let valid = try Data(contentsOf: workspace.foldersURL)
    let invalid = valid + Data("!".utf8)
    try invalid.write(to: workspace.foldersURL)

    let reopened = try makeWorkspace()
    try await reopened.reload()
    #expect(reopened.session("old") != nil)
    #expect(reopened.foldersError != nil)
    let reopenedProject = reopened.project(at: repo)
    #expect(throws: (any Error).self) { try reopened.createFolder(in: reopenedProject, named: "New") }
    #expect(try Data(contentsOf: reopened.foldersURL) == invalid)

    try valid.write(to: reopened.foldersURL)
    let added = try reopened.createFolder(in: reopenedProject, named: "New")
    #expect(reopenedProject.folders == [original, added])
    #expect(reopened.foldersError == nil)
  }

  @Test func initiatedPromptLeavesLastPrompt() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("a", folder: "-repo", lines: [message(cwd: repo.path), ["type": "last-prompt", "lastPrompt": "Fix it"]], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    let live = try await workspace.open(session)

    try await live.send("Please continue.", initiator: .quitAutoResume)
    try await until { session.transcript.turns.last?.status == .completed }
    #expect(session.lastPrompt == "Fix it")

    await live.close()
  }

  @Test func openSeedsTheTaskListFromHistory() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("a", folder: "-repo", lines: [
      ["type": "user", "cwd": .string(repo.path), "turnPosition": ["turnIndex": 1], "message": ["role": "user", "content": "Plan it"]],
      ["type": "assistant", "message": ["id": "m1", "model": "claude-test", "role": "assistant", "content": [["type": "tool_use", "id": "t1", "name": "TaskCreate", "input": ["subject": "Write tests", "description": "Cover the reducer", "activeForm": "Writing tests"]]]]],
      ["type": "user", "toolUseResult": ["task": ["id": "1", "subject": "Write tests"]], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "Task #1 created"]]]],
      ["type": "assistant", "message": ["id": "m2", "model": "claude-test", "role": "assistant", "content": [["type": "tool_use", "id": "t2", "name": "TaskUpdate", "input": ["taskId": "1", "status": "in_progress"]]]]],
      ["type": "user", "toolUseResult": ["success": true, "taskId": "1"], "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t2", "content": "Updated task #1"]]]]
    ], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try #require(workspace.session("a"))
    let live = try await workspace.open(session)

    #expect(live.taskList.tasks.map(\.subject) == ["Write tests"])
    #expect(live.taskList.tasks.first?.status == .inProgress)
    #expect(live.taskList.tasks.first?.activeForm == "Writing tests")

    await live.close()
  }

  @Test func closingABlankSessionForgetsIt() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("parent", folder: "-repo", lines: [message(cwd: repo.path)], age: 0)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let parent = try #require(workspace.session("parent"))
    let blank = try await workspace.start(in: repo, parent: parent)
    let used = try await workspace.start(in: repo, parent: parent)
    let records = { try String(contentsOf: workspace.recordsURL, encoding: .utf8) }

    try await used.live?.send("hello")
    try await until { used.transcript.turns.first?.status == .completed }
    #expect(try records().contains(blank.id))

    try await workspace.close(blank)
    try await workspace.close(used)

    #expect(blank.live?.isRunning == false)
    #expect(used.live?.isRunning == false)
    #expect(workspace.session(blank.id) == nil)
    #expect(workspace.session(used.id) === used)
    #expect(parent.children.map(\.id) == [used.id])
    #expect(!(try records().contains(blank.id)))
    #expect(try records().contains(used.id))

    // A reload keeps the used session, whose transcript the fake CLI never writes, and does not bring the blank one back.
    try await workspace.reload()
    #expect(workspace.session(blank.id) == nil)
    #expect(workspace.projects.first?.sessions.map(\.id).sorted() == ["parent", used.id].sorted())
  }

  @Test func failedStartLeavesNoSession() async throws {
    // The test may finish before anything is written under the root.
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch CocoaError.fileNoSuchFile {
      } catch {
        Issue.record(error)
      }
    }
    let workspace = Workspace(recordsDirectory: recordsDirectory, projectsDirectory: projectsDirectory, sessionsDirectory: sessionsDirectory, installation: ClaudeInstallation(executable: root.appending(path: "missing"), searchPath: "/usr/bin:/bin"), customModels: ModelServers())

    await #expect(throws: (any Error).self) { try await workspace.start(in: FileManager.default.temporaryDirectory) }
    #expect(workspace.projects.isEmpty)
  }

  @Test func failedRecordSaveLeavesNoSession() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data().write(to: recordsDirectory)

    let workspace = try makeWorkspace()
    let directory = FileManager.default.temporaryDirectory
    await #expect(throws: (any Error).self) {
      try await workspace.start(in: directory, settings: SessionSettings(effort: "high"))
    }

    try FileManager.default.removeItem(at: recordsDirectory)
    let session = try await workspace.start(in: directory)
    #expect(workspace.projects.flatMap(\.sessions).map(\.id) == [session.id])
    try await workspace.close(session)
  }

  @Test func followsExternalOwnerOfLocallyStartedSession() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace()
    let directory = FileManager.default.temporaryDirectory
    let session = try await workspace.start(in: directory)
    let live = try #require(session.live)

    try await live.send("local prompt")
    try await until { session.transcript.turns.first?.status == .completed }
    try await workspace.close(session)
    try await until { !live.isRunning }

    try writeTranscript(session.id, folder: "project", lines: [message(cwd: directory.path), ["type": "last-prompt", "lastPrompt": "external prompt"]], age: 0)
    try FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
    let owner: JSONValue = ["pid": .number(Double(ProcessInfo.processInfo.processIdentifier)), "sessionId": .string(session.id), "status": "idle"]
    try owner.encoded().write(to: sessionsDirectory.appending(path: "owner.json"))

    await workspace.readOwners()
    #expect(session.owner != nil)
    #expect(session.transcriptFile != nil)
    #expect(session.lastPrompt == "external prompt")
  }

  @Test func streamingHoldsTheReplyUntilTheTranscriptHasIt() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("stream")
    try await until { live.streaming.blocks == [.text("par")] }
    let partialRevision = session.transcriptRevision
    #expect(session.transcript.messages.allSatisfy { if case .assistant = $0.kind { false } else { true } })

    try await until { session.transcript.turns.first?.status == .completed }
    #expect(session.transcriptRevision > partialRevision)
    #expect(live.streaming.blocks.isEmpty)
    #expect(session.transcript.turns.first?.items.contains { $0.content == .text("partial") } == true)

    await live.close()
  }

  @Test func firstPromptTitlesANewSession() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("fix the login test")
    try await until { session.customTitle == "Title for fix the login test" }
    try await until { session.transcript.turns.first?.status == .completed }

    // Later prompts keep the first title.
    try await live.send("and the signup test")
    try await until { session.transcript.turns.count == 2 && session.transcript.turns[1].status == .completed }
    #expect(session.title == "Title for fix the login test")
    #expect(live.issues.isEmpty)

    await live.close()
  }

  @Test func sessionRenamedHereGetsNoGeneratedTitle() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try workspace.rename(session, to: "Mine")
    try await live.send("fix the login test")
    try await until { session.transcript.turns.first?.status == .completed }
    #expect(session.customTitle == nil)
    #expect(session.title == "Mine")

    await live.close()
  }

  @Test func activityFollowsTaskSummaryAndClearsWithTheTurn() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    #expect(live.activity == nil)
    try await live.send("summary")
    try await until { live.activity == "Reading the docs" }
    #expect(session.transcript.turns.first?.status == .running)

    // The fake CLI sends no clearing frame, so the result alone ends the activity.
    try await until { session.transcript.turns.first?.status == .completed }
    #expect(live.activity == nil)

    await live.close()
  }

  @Test func settingsAreKnownBeforeTheFirstTurnAndFollowPicks() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    #expect(live.applied.model == "claude-test")
    #expect(live.modelInfo?.value == "default")
    #expect(live.applied.effort == "medium")
    #expect(live.applied.permissionMode == .default)
    #expect(live.applied.fastMode == false)
    #expect(session.settings == SessionSettings())

    try await live.setModel("small")
    try await live.setEffort("high")
    try await live.setPermissionMode(.plan)
    try await live.setFastMode(true)

    #expect(live.applied.model == "claude-small")
    #expect(live.modelInfo?.displayName == "Small")
    #expect(live.applied.effort == "high")
    #expect(live.applied.permissionMode == .plan)
    #expect(live.applied.fastMode == true)
    #expect(session.settings == SessionSettings(model: "small", effort: "high", permissionMode: .plan, fastMode: true))

    // A refused pick throws and leaves the value where it was.
    await #expect(throws: EngineError.self) { try await live.setPermissionMode(.bypassPermissions) }
    await #expect(throws: EngineError.self) { try await live.setModel("ghost") }
    #expect(live.applied.permissionMode == .plan)
    #expect(live.applied.model == "claude-small")
    #expect(session.settings.model == "small")

    // The first turn's init frame agrees with what was read before it.
    try await live.send("hello")
    try await until { session.transcript.turns.first?.status == .completed }
    #expect(live.applied.model == "claude-small")
    #expect(live.applied.permissionMode == .plan)

    await live.close()
  }

  @Test func settingsAreSavedAndPassedOnEveryLaunch() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    let workspace = try makeWorkspace()
    let picks = SessionSettings(model: "small", effort: "high", permissionMode: .plan, fastMode: true)
    let session = try await workspace.start(in: repo, settings: picks)
    let live = try #require(session.live)

    // The fake CLI takes the model, effort and mode from its launch flags; fast mode is applied after `initialize`.
    #expect(live.applied.model == "claude-small")
    #expect(live.applied.effort == "high")
    #expect(live.applied.permissionMode == .plan)
    #expect(live.applied.fastMode == true)
    #expect(try await live.engine.settings()["effective"]?["fastMode"] == true)
    #expect(session.settings == picks)

    try await live.setEffort("low")
    try await live.send("permission")
    try await until { !live.pendingPermissions.isEmpty }
    let request = try #require(live.pendingPermissions.first)
    live.respond(to: request, with: .allow(updatedPermissions: request.suggestions))
    try await until { session.transcript.turns.first?.status == .completed }
    await live.close()
    try await until { !live.isRunning }

    // A new workspace reads the picks back from records.json and a resume launches with them.
    try writeTranscript(session.id, folder: "-repo", lines: [message(cwd: repo.path)], age: 0)
    let fresh = try makeWorkspace()
    try await fresh.reload()
    let reloaded = try #require(fresh.session(session.id))
    let saved = SessionSettings(model: "small", effort: "low", permissionMode: .acceptEdits, fastMode: true)

    #expect(reloaded.settings == saved)

    let resumed = try await fresh.open(reloaded)

    #expect(resumed.applied.model == "claude-small")
    #expect(resumed.applied.effort == "low")
    #expect(resumed.applied.permissionMode == .acceptEdits)
    #expect(resumed.applied.fastMode == true)
    #expect(reloaded.settings == saved)

    await resumed.close()
  }

  @Test func blankSessionWithoutPicksLeavesNoRecord() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)

    #expect(!FileManager.default.fileExists(atPath: workspace.recordsURL.path))
    try await session.live?.setPermissionMode(.acceptEdits)
    #expect(try String(contentsOf: workspace.recordsURL, encoding: .utf8).contains("acceptEdits"))

    try await workspace.close(session)
    #expect(!(try String(contentsOf: workspace.recordsURL, encoding: .utf8).contains(session.id)))
  }

  @Test func customModelAloneSavesARecordThatSurvivesReload() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    let workspace = try makeWorkspace(customModels: withServer)
    let ref = customModel
    let session = try await workspace.start(in: repo, customModel: ref)

    #expect(session.customModel == ref)
    #expect(try String(contentsOf: workspace.recordsURL, encoding: .utf8).contains(ref.serverId.uuidString))
    await session.live?.close()

    try writeTranscript(session.id, folder: "-repo", lines: [message(cwd: repo.path)], age: 0)
    let fresh = try makeWorkspace()
    try await fresh.reload()

    #expect(fresh.session(session.id)?.customModel == ref)
  }

  @Test func customModelWhoseServerIsGoneDoesNotLaunch() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    let workspace = try makeWorkspace()
    let ref = CustomModelRef(serverId: UUID(), modelId: "qwen/qwen3.8-27b")

    await #expect(throws: CustomModelLaunch.Failure.serverMissing(ref)) { try await workspace.start(in: repo, customModel: ref) }
    #expect(workspace.projects.flatMap(\.sessions).isEmpty)
  }

  /// Writes a conversation `claude` ran in a terminal on `model`, with no record, and returns it reloaded.
  func terminalConversation(on model: String, in workspace: Workspace) async throws -> Session {
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("terminal", folder: "-repo", lines: [
      ["type": "user", "cwd": .string(repo.path), "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "Earlier"]],
      ["type": "assistant", "message": ["id": "m1", "model": .string(model), "role": "assistant", "content": [["type": "text", "text": "Earlier reply"]]]]
    ], age: 0)
    try await workspace.reload()
    return try #require(workspace.session("terminal"))
  }

  @Test func terminalConversationOnAListedModelResumesOnItsServer() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let ref = customModel
    let workspace = try makeWorkspace(customModels: ModelServers(servers: [ref.serverId], matches: [ref.modelId: .success(ref)]))
    let session = try await terminalConversation(on: ref.modelId, in: workspace)

    let live = try await workspace.open(session)
    #expect(session.customModel == ref)
    await live.close()

    let fresh = try makeWorkspace()
    try await fresh.reload()
    #expect(fresh.session(session.id)?.customModel == ref)
  }

  @Test func terminalConversationOnAnUnlistedModelResumesOnClaude() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace(customModels: withServer)
    let session = try await terminalConversation(on: "arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/abc", in: workspace)

    let live = try await workspace.open(session)
    #expect(session.customModel == nil)
    await live.close()
  }

  @Test func terminalConversationOnAModelTwoServersListDoesNotResume() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let ref = customModel
    let workspace = try makeWorkspace(customModels: ModelServers(servers: [ref.serverId], matches: [ref.modelId: .failure(.modelAmbiguous(ref.modelId))]))
    let session = try await terminalConversation(on: ref.modelId, in: workspace)

    await #expect(throws: CustomModelLaunch.Failure.modelAmbiguous(ref.modelId)) { try await workspace.open(session) }
    #expect(session.live == nil)
  }

  @Test func terminalConversationOnClaudeResumesOnClaude() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace(customModels: withServer)
    let session = try await terminalConversation(on: "claude-opus-5-5", in: workspace)

    let live = try await workspace.open(session)
    #expect(session.customModel == nil)
    await live.close()
  }

  @Test func customModelLeavesPlanUsageAlone() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    let workspace = try makeWorkspace(customModels: withServer)
    workspace.onPlanUsage = { _, _ in Issue.record("A custom model's session reported plan usage.") }
    let session = try await workspace.start(in: repo, customModel: customModel)
    let live = try #require(session.live)
    await live.readPlanUsage()
    await live.close()

    var reported: [PlanUsage] = []
    var plans: [String?] = []
    workspace.onPlanUsage = { usage, plan in
      reported.append(usage)
      plans.append(plan)
    }
    let claude = try await workspace.start(in: repo)
    await claude.live?.readPlanUsage()
    #expect(reported.first?.limits.first?.percent == 30)
    #expect(plans == ["Claude Max"])
    await claude.live?.close()
  }

  @Test func forkKeepsTheCustomModel() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)

    let workspace = try makeWorkspace(customModels: withServer)
    try await workspace.reload()
    let ref = customModel
    let source = try await workspace.start(in: repo, customModel: ref)
    try writeTranscript(source.id, folder: "-repo", lines: [
      ["type": "user", "uuid": "p1", "cwd": .string(repo.path), "turnPosition": ["turnIndex": 1], "turnOrigin": "human", "message": ["role": "user", "content": "First"]],
      ["type": "assistant", "uuid": "a1", "message": ["id": "m1", "model": "qwen/qwen3.8-27b", "role": "assistant", "content": [["type": "text", "text": "One"]]]]
    ], age: 0)

    let fork = try await workspace.fork(source, at: "a1")
    #expect(fork.customModel == ref)
    // One record each for the source and the fork.
    #expect(try String(contentsOf: workspace.recordsURL, encoding: .utf8).components(separatedBy: ref.serverId.uuidString).count == 3)

    for session in [source, fork] { await session.live?.close() }
  }

  @Test func recordOfASessionThatNeverRanIsPrunedOnReload() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeTranscript("kept", folder: "-repo", lines: [message(cwd: repo.path)], age: 0)

    // An app that quits closes the process without telling the workspace.
    let first = try makeWorkspace()
    try await first.reload()
    try first.rename(try #require(first.session("kept")), to: "Mine")
    let blank = try await first.start(in: repo, settings: SessionSettings(effort: "high"))
    await blank.live?.engine.close()
    #expect(try String(contentsOf: first.recordsURL, encoding: .utf8).contains(blank.id))

    let second = try makeWorkspace()
    try await second.reload()
    let records = try String(contentsOf: second.recordsURL, encoding: .utf8)

    #expect(!records.contains(blank.id))
    #expect(second.session("kept")?.title == "Mine")

    // A session that is live keeps its record through a reload, transcript or not.
    let live = try await second.start(in: repo, settings: SessionSettings(effort: "low"))
    try await second.reload()
    #expect(live.settings.effort == "low")
    #expect(try String(contentsOf: second.recordsURL, encoding: .utf8).contains(live.id))
    try await second.close(live)
  }

  @Test func pickInFlightDoesNotBringBackAClosedBlankSession() async throws {
    // The test may finish before anything is written under the root.
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch CocoaError.fileNoSuchFile {
      } catch {
        Issue.record(error)
      }
    }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    // The fake CLI answers the context read 0.3 seconds late, so the pick is still waiting on it when the session closes.
    let pick = Task { try await live.setModel("small") }
    try await Task.sleep(for: .milliseconds(100))
    try await workspace.close(session)
    _ = await pick.result

    #expect(workspace.session(session.id) == nil)
    #expect(!FileManager.default.fileExists(atPath: workspace.recordsURL.path))
  }

  @Test func agentsLeftRunningStopWhenTheProcessExits() async throws {
    // The test may finish before anything is written under the root.
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch CocoaError.fileNoSuchFile {
      } catch {
        Issue.record(error)
      }
    }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("orphan")
    try await until { !live.isRunning }

    #expect(session.transcript.tasks.map(\.status) == [.stopped])
    #expect(session.transcript.turns.map(\.status) == [.ended])
  }

  @Test func contextUsageIsReadAtLaunchAndAfterEachTurn() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await until { live.contextUsage?.totalTokens == 120 }
    #expect(live.contextUsage?.maxTokens == 200_000)

    try await live.send("hello")
    try await until { live.contextUsage?.totalTokens == 1120 }
    try await live.send("again")
    try await until { live.contextUsage?.totalTokens == 2120 }
    #expect(live.issues.isEmpty)

    await live.close()
  }

  @Test func permissionModeFollowsTheCLI() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let workspace = try makeWorkspace()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("permission")
    try await until { !live.pendingPermissions.isEmpty }
    let request = try #require(live.pendingPermissions.first)

    // Allowing with the CLI's suggestions is "allow all edits this session": the CLI moves to acceptEdits itself.
    live.respond(to: request, with: .allow(updatedPermissions: request.suggestions))
    try await until { live.applied.permissionMode == .acceptEdits }
    #expect(session.settings.permissionMode == .acceptEdits)

    try await until { session.transcript.turns.first?.status == .completed }
    try await live.send("plan")
    try await until { !live.pendingPermissions.isEmpty }
    live.respond(to: try #require(live.pendingPermissions.first), with: .approvePlan(continuingIn: .default))
    try await until { live.applied.permissionMode == .default }
    #expect(session.settings.permissionMode == .default)

    await live.close()
  }

  @Test func permissionPromptWaitsForResponse() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)

    let workspace = try makeWorkspace()
    try await workspace.reload()
    let session = try await workspace.start(in: FileManager.default.temporaryDirectory)
    let live = try #require(session.live)

    try await live.send("permission")
    try await until { !live.pendingPermissions.isEmpty }
    try await until { live.state == .requiresAction }
    #expect(live.pendingPermissions.first?.toolName == "Bash")

    live.respond(to: try #require(live.pendingPermissions.first), with: .allow())
    try await until { session.transcript.turns.first?.status == .completed }
    #expect(live.pendingPermissions.isEmpty)

    await live.close()
  }
}

/// Scans the real `~/.claude/projects` without changing it. Opt in with CLAUDE_ENGINE_LIVE=1.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["CLAUDE_ENGINE_LIVE"] == "1"))
struct LiveWorkspaceTests {
  @Test func scansRealProjects() async throws {
    let records = FileManager.default.temporaryDirectory.appending(path: "claude-workspace-live-\(UUID().uuidString)")
    let workspace = Workspace(recordsDirectory: records, customModels: ModelServers())
    let clock = ContinuousClock()
    let elapsed = try await clock.measure { try await workspace.reload() }
    let sessions = workspace.projects.flatMap(\.sessions)

    print("Scanned \(sessions.count) sessions in \(workspace.projects.count) projects in \(elapsed)")
    #expect(!workspace.projects.isEmpty)
    #expect(workspace.unreadable.isEmpty)
  }

  /// Launches the real CLI and changes its settings without running a turn, so it uses no quota.
  @Test func realSessionReportsAndTakesSettings() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "claude-workspace-live-\(UUID().uuidString)")
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: root.appending(path: "repo"), withIntermediateDirectories: true)
    let workspace = Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: root.appending(path: "projects"), customModels: ModelServers())
    let session = try await workspace.start(in: root.appending(path: "repo"), settings: SessionSettings(model: "haiku", effort: "low", permissionMode: .plan))
    let live = try #require(session.live)

    #expect(live.applied.model?.contains("haiku") == true)
    #expect(live.modelInfo?.value == "haiku")
    #expect(live.applied.effort == "low")
    #expect(live.applied.permissionMode == .plan)
    #expect(live.applied.fastMode == false)

    try await live.setPermissionMode(.acceptEdits)
    try await live.setEffort("medium")
    #expect(live.applied.permissionMode == .acceptEdits)
    #expect(live.applied.effort == "medium")
    await #expect(throws: EngineError.self) { try await live.setPermissionMode(.bypassPermissions) }
    #expect(live.applied.permissionMode == .acceptEdits)

    for _ in 0..<200 where live.contextUsage == nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect((live.contextUsage?.maxTokens ?? 0) > 0)
    #expect(session.settings == SessionSettings(model: "haiku", effort: "medium", permissionMode: .acceptEdits))
    print("Live settings: \(live.applied.model ?? "nil"), \(live.applied.effort ?? "nil"), \(live.applied.permissionMode?.rawValue ?? "nil"), context \(live.contextUsage?.totalTokens ?? 0) of \(live.contextUsage?.maxTokens ?? 0), issues \(live.issues)")
    #expect(live.issues.isEmpty)
    try await workspace.close(session)
  }

  @Test func loadsEveryRealHistory() async throws {
    let workspace = Workspace(recordsDirectory: FileManager.default.temporaryDirectory.appending(path: "claude-workspace-live-\(UUID().uuidString)"), customModels: ModelServers())
    try await workspace.reload()
    let sessions = workspace.projects.flatMap(\.sessions)
    var failures: [String] = []
    var turns = 0
    let elapsed = await ContinuousClock().measure {
      for session in sessions {
        do {
          try await workspace.loadHistory(session)
          turns += session.transcript.turns.count
        } catch {
          failures.append(error.localizedDescription)
        }
      }
    }

    print("Loaded \(sessions.count) histories with \(turns) turns in \(elapsed)")
    for failure in failures.prefix(5) { print(failure.prefix(300)) }
    #expect(failures.isEmpty)
  }
}
