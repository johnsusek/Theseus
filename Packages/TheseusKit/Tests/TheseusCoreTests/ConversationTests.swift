import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
import TestSupport
import TheseusCore

@MainActor
struct ConversationTests {
  struct Declined: Error {}

  final class Trust {
    var allows = false
  }

  let root = URL.temporaryDirectory.appending(path: "ConversationTests-\(UUID())")
  var project: URL { root.appending(path: "project") }
  var modelServers: ModelServerCatalog { .inside(root) }

  func makeWorkspace() async throws -> Workspace {
    let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "ClaudeWorkspaceTests/Fixtures/fake_claude.py")
    let installation = ClaudeInstallation(executable: fixture, searchPath: "/usr/bin:/bin")
    let workspace = Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: root.appending(path: "projects"), sessionsDirectory: root.appending(path: "sessions"), desktopSessionsDirectory: root.appending(path: "desktop"), installation: installation, customModels: modelServers)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root.appending(path: "projects"), withIntermediateDirectories: true)
    try await workspace.reload()
    return workspace
  }

  func makeConversation(_ workspace: Workspace, in folder: URL? = nil, authorize: @escaping Workspace.LaunchAuthorization = { _ in }) -> Conversation {
    Conversation(workspace: workspace, project: folder ?? project, attachedPaths: AttachedPaths(directory: root), configure: { _ in }, authorize: authorize, worktreeKept: { kept in Issue.record("Kept \(kept.path.path)") })
  }

  /// Steps that pass the attachments through and record each prompt handed back.
  func steps(_ returned: @escaping @MainActor (SentPrompt, String, SendFailure?) -> Void = { prompt, _, _ in Issue.record("\(prompt.text) came back") }) -> SendSteps {
    SendSteps(authorize: { _ in }, rewound: { _ in }, importAttachments: { $0 }, returned: returned)
  }

  /// A conversation of a session that already exists, whose transcript holds `frames`.
  func attached(_ frames: [JSONValue]) throws -> Conversation {
    let conversation = makeConversation(Workspace(recordsDirectory: root.appending(path: "records"), customModels: modelServers))
    let session = Session(id: "existing", workingDirectory: project, updatedAt: .now)
    session.transcript = try transcript(frames)
    conversation.attach(session)
    return conversation
  }

  /// Starts the process and waits for this start's outcome; a start that a later one replaces never settles.
  func started(_ conversation: Conversation) async -> Result<Session, any Error> {
    await withCheckedContinuation { continuation in
      conversation.start { result, _ in continuation.resume(returning: result) }
    }
  }

  func until(_ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)

    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
  }

  func git(_ arguments: String) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", "git " + arguments]
    process.currentDirectoryURL = project
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, "git \(arguments)")
  }

  /// Sends `flags`, which the fake CLI answers with the arguments it was launched with.
  func launchFlags(_ session: Session) async throws -> String {
    try await #require(session.live).send("flags")
    try await until { session.transcript.turns.last?.result != nil }

    return try #require(session.transcript.turns.last?.result?.result)
  }

  @Test func newConversationStartsItsProcess() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let conversation = makeConversation(try await makeWorkspace())
    #expect(conversation.isBlank)

    let session = try await started(conversation).get()
    #expect(conversation.session === session)
    #expect(try await conversation.starting?.value === session)
    #expect(!conversation.startFailed)
    #expect(!conversation.needsStart)
    #expect(conversation.isBlank)

    await session.live?.close()
    #expect(conversation.needsStart)
  }

  @Test func failedStartNeedsAStartAndTheNextOneTakes() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let trust = Trust()
    let conversation = makeConversation(try await makeWorkspace()) { _ in
      if !trust.allows { throw Declined() }
    }

    await #expect(throws: Declined.self) { try await started(conversation).get() }
    #expect(conversation.startFailed)
    #expect(conversation.needsStart)
    #expect(conversation.session == nil)

    trust.allows = true
    let session = try await started(conversation).get()
    #expect(!conversation.startFailed)
    #expect(!conversation.needsStart)

    await session.live?.close()
  }

  @Test func laterStartTakesTheConversation() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    var asked = 0
    var settled: [Int] = []
    let workspace = try await makeWorkspace()
    let conversation = makeConversation(workspace) { _ in
      asked += 1

      if asked == 1 { try await Task.sleep(for: .milliseconds(300)) }
    }

    conversation.start { _, generation in settled.append(generation) }
    let first = try #require(conversation.starting)
    let second = try await started(conversation).get()
    let replaced = try await first.value
    try await until { workspace.session(replaced.id) == nil && replaced.live?.isRunning != true }

    #expect(settled.isEmpty)
    #expect(conversation.generation == 2)
    #expect(conversation.session === second)
    #expect(replaced !== second)
    #expect(workspace.session(replaced.id) == nil)
    #expect(replaced.live?.isRunning != true)

    await second.live?.close()
  }

  @Test func replacedStartsFailureLeavesTheLaterStart() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    var asked = 0
    var failed: [Int] = []
    let conversation = makeConversation(try await makeWorkspace()) { _ in
      asked += 1
      guard asked == 1 else { return }

      try await Task.sleep(for: .milliseconds(300))
      throw Declined()
    }

    conversation.start { result, generation in
      if case .failure = result { failed.append(generation) }
    }
    let second = try await started(conversation).get()
    try await until { !failed.isEmpty }

    #expect(failed == [1])
    #expect(!conversation.startFailed)
    #expect(!conversation.needsStart)
    #expect(conversation.session === second)

    await second.live?.close()
  }

  @Test func closingBeforeTheFirstPromptDiscardsTheSession() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try await makeWorkspace()
    let conversation = makeConversation(workspace)
    let session = try await started(conversation).get()

    conversation.close()
    try await until { workspace.session(session.id) == nil && session.live?.isRunning != true }

    #expect(conversation.isClosed)
    #expect(workspace.session(session.id) == nil)
    #expect(session.live?.isRunning != true)
  }

  @Test func closingAfterASendKeepsTheSession() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try await makeWorkspace()
    let conversation = makeConversation(workspace)
    let session = try await started(conversation).get()
    let (prompt, edited) = conversation.queue("Hello", attachments: [])

    conversation.deliver(prompt, editing: edited, applying: nil, after: conversation.starting, steps: steps())
    await conversation.close().value

    #expect(conversation.hasSent)
    #expect(!conversation.isBlank)
    #expect(workspace.session(session.id) === session)
    #expect(session.live?.isRunning == true)

    await session.live?.close()
  }

  @Test func existingSessionCountsAsSentAndNeedsNoStart() async throws {
    let workspace = Workspace(recordsDirectory: root.appending(path: "records"), customModels: modelServers)
    let conversation = makeConversation(workspace)
    let session = Session(id: "existing", workingDirectory: project, updatedAt: .now)

    conversation.attach(session)

    #expect(conversation.session === session)
    #expect(conversation.hasSent)
    #expect(!conversation.isBlank)
    #expect(!conversation.needsStart)
    #expect(try await conversation.starting?.value === session)
  }

  @Test func customModelLaunchesWithItsServersSettings() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let server = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://127.0.0.1:1234")), contextTokens: 32_768)
    try modelServers.save(server)
    let workspace = try await makeWorkspace()
    let session = try await workspace.start(in: project, customModel: CustomModelRef(serverId: server.id, modelId: "qwen/qwen3.8-27b"))
    let flags = try await launchFlags(session)

    #expect(flags.contains("--model qwen/qwen3.8-27b"))
    #expect(flags.contains(#""ANTHROPIC_BASE_URL":"http://127.0.0.1:1234""#))
    #expect(flags.contains(#""CLAUDE_CODE_MAX_CONTEXT_TOKENS":"32768""#))
    await session.live?.close()
  }

  @Test func worktreeAndProviderReachTheNextLaunch() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try await makeWorkspace()
    let conversation = makeConversation(workspace)
    // Without a process there is nothing to start over.
    #expect(!conversation.toggleWorktree())
    #expect(conversation.worktree == nil)

    let first = try await started(conversation).get()
    #expect(conversation.toggleWorktree())
    let worktree = try #require(conversation.worktree)
    #expect(worktree.wholeMatch(of: /theseus-[0-9a-f]{8}/) != nil)
    #expect(conversation.session == nil)
    try await until { workspace.session(first.id) == nil && first.live?.isRunning != true }
    #expect(workspace.session(first.id) == nil)

    // A blank conversation can switch once its process has answered `initialize`.
    let second = try await started(conversation).get()
    try await until { second.live?.initializeInfo != nil }

    // No server in Settings has this id, so the launch that got the custom model refuses it.
    let model = CustomModelRef(serverId: UUID(), modelId: "model")
    #expect(conversation.switchProvider(to: model))
    #expect(conversation.customModel == model)
    #expect(conversation.worktree != worktree)

    guard case .failure(let error) = await started(conversation), case .serverMissing(let missing) = error as? CustomModelLaunch.Failure else {
      Issue.record("The launch did not get the custom model.")
      return
    }

    #expect(missing == model)

    // A failed start can switch too.
    #expect(conversation.switchProvider(to: nil))
    let renamed = try #require(conversation.worktree)
    let third = try await started(conversation).get()
    #expect(third.customModel == nil)
    #expect(try await launchFlags(third).contains("--worktree \(renamed)"))

    // A conversation with a turn stays where it is.
    #expect(!conversation.toggleWorktree())
    #expect(!conversation.switchProvider(to: model))
    #expect(conversation.worktree == renamed)
    #expect(conversation.customModel == nil)

    _ = try await started(conversation).get()
    #expect(conversation.toggleWorktree())
    #expect(conversation.worktree == nil)

    let fifth = try await started(conversation).get()
    #expect(try await !launchFlags(fifth).contains("--worktree"))

    await fifth.live?.close()
  }

  @Test func switchingProviderRemovesTheOldWorktree() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try await makeWorkspace()
    try git("init -q && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init")

    let conversation = makeConversation(workspace)
    _ = try await started(conversation).get()
    #expect(conversation.toggleWorktree())
    let old = try #require(conversation.worktree)
    let second = try await started(conversation).get()
    try await until { second.live?.initializeInfo != nil }
    // The fake CLI makes no worktree, so the test makes the one `--worktree` would have.
    try git("worktree add -q .claude/worktrees/\(old) -b worktree-\(old)")
    #expect(try await ClaudeWorktree.list(in: project).map(\.name) == [old])

    #expect(conversation.switchProvider(to: nil))
    #expect(conversation.worktree != old)
    try await until { second.live?.isRunning != true }
    var remaining = [old]

    for _ in 0..<200 where !remaining.isEmpty {
      try await Task.sleep(for: .milliseconds(25))
      remaining = try await ClaudeWorktree.list(in: project).map(\.name)
    }

    #expect(remaining.isEmpty)
  }

  @Test func startingOverKeepsTheWorktreeItLaunchesIn() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try await makeWorkspace()
    try git("init -q && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init")

    let conversation = makeConversation(workspace)
    _ = try await started(conversation).get()
    #expect(conversation.toggleWorktree())
    let name = try #require(conversation.worktree)
    let ended = try await started(conversation).get()
    try git("worktree add -q .claude/worktrees/\(name) -b worktree-\(name)")
    await ended.live?.close()
    #expect(conversation.needsStart)

    let next = try await started(conversation).get()
    #expect(try await launchFlags(next).contains("--worktree \(name)"))
    try await until { workspace.session(ended.id) == nil }
    try await Task.sleep(for: .milliseconds(500))

    #expect(try await ClaudeWorktree.list(in: project).map(\.name) == [name])

    await next.live?.close()
  }

  @Test func onlyAGitProjectCanUseAWorktree() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = Workspace(recordsDirectory: root.appending(path: "records"), customModels: modelServers)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    #expect(!makeConversation(workspace).canUseWorktree)

    try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
    #expect(makeConversation(workspace).canUseWorktree)
    #expect(!makeConversation(workspace, in: workspace.scratchDirectory).canUseWorktree)
  }

  @Test func draftMovesToTheSessionOnceAPromptIsSent() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let conversation = makeConversation(try await makeWorkspace())
    #expect(conversation.draftKey == .newConversation(project: project))

    let session = try await started(conversation).get()
    #expect(conversation.draftKey == .newConversation(project: project))

    _ = conversation.queue("Hello", attachments: [])
    #expect(conversation.draftKey == .session(session.id))

    await session.live?.close()
    #expect(try attached([]).draftKey == .session("existing"))
  }

  @Test func historyGivesAConversationWithoutPicksTheOnesItsTranscriptRecorded() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let reply: JSONValue = ["type": "assistant", "requestedModel": "opus", "effort": "high", "message": ["id": "m", "model": "claude-opus-5-5", "content": [["type": "text", "text": "Done."]], "usage": ["speed": "fast"]], "parent_tool_use_id": nil]
    let conversation = try attached([prompt("Go"), reply, finished()])
    let session = try #require(conversation.session)

    try await conversation.loadHistory()

    #expect(session.settings.model == "opus")
    #expect(session.settings.effort == "high")
    #expect(session.settings.fastMode == true)
    let reloaded = Session(id: session.id, workingDirectory: project, updatedAt: .now)
    RecordStore(directory: root.appending(path: "records")).apply(to: reloaded)
    #expect(reloaded.settings == session.settings)

    // Picks saved here win over the transcript's.
    let picked = try attached([prompt("Go"), reply, finished()])
    let pickedSession = try #require(picked.session)
    pickedSession.settings = SessionSettings(model: "haiku")
    try await picked.loadHistory()
    #expect(pickedSession.settings == SessionSettings(model: "haiku"))
  }

  @Test func echoedPromptsLeaveSent() throws {
    let conversation = try attached([])
    let first = conversation.queue("First", attachments: []).prompt
    let second = conversation.queue("Second", attachments: []).prompt
    let session = try #require(conversation.session)
    session.transcript = try transcript([.object(["type": "user", "isReplay": true, "uuid": .string(first.uuid), "timestamp": "2026-11-20T10:00:00.000Z", "message": ["content": "First"], "parent_tool_use_id": nil])])

    conversation.syncWithTranscript()

    #expect(conversation.sent == [second])
  }

  @Test func editKeepsTheFirstDraftUntilAnotherVersionTakesItsTurn() throws {
    let conversation = try attached([prompt("One"), said("1"), finished(), prompt("Two", at: "10:01:00"), said("2"), finished()])
    let turns = try #require(conversation.session?.transcript.turns)

    #expect(conversation.beginEdit(of: turns[1].id, resumingAt: "a-1", draft: "typed", attachments: []))
    #expect(conversation.beginEdit(of: turns[0].id, resumingAt: "a-0", draft: "Two", attachments: []))
    #expect(conversation.edit?.promptId == "u-10:00:00")
    #expect(conversation.edit?.draft == "typed")
    #expect(!conversation.beginEdit(of: 99, resumingAt: "a-9", draft: "", attachments: []))

    conversation.syncWithTranscript()
    #expect(conversation.edit != nil)

    conversation.session?.transcript = try transcript([prompt("One again", at: "10:02:00")])
    conversation.syncWithTranscript()
    #expect(conversation.edit == nil)

    let again = try #require(conversation.session?.transcript.turns.first?.id)
    #expect(conversation.beginEdit(of: again, resumingAt: "a-0", draft: "typed", attachments: []))
    #expect(conversation.cancelEdit()?.draft == "typed")
    #expect(conversation.edit == nil)
  }

  @Test func promptsComeBackInTheOrderTheyWereSent() async throws {
    let conversation = try attached([prompt("One"), said("1"), finished()])
    let turn = try #require(conversation.session?.transcript.turns.first?.id)
    var returned: [String] = []
    let record: @MainActor (SentPrompt, String, SendFailure?) -> Void = { prompt, prefix, failure in
      #expect(prefix.isEmpty)

      if let failure { Issue.record("Failed: \(failure)") }

      returned.append(prompt.text)
    }

    #expect(conversation.beginEdit(of: turn, resumingAt: "a-0", draft: "", attachments: []))
    let (first, edited) = conversation.queue("First", attachments: [])
    #expect(conversation.edit == nil)
    #expect(conversation.rewinding?.turn == turn)

    let slow = Task<Session, any Error> {
      try await Task.sleep(for: .milliseconds(200))
      throw Declined()
    }
    conversation.deliver(first, editing: edited, applying: nil, after: slow, steps: steps(record))

    let (second, _) = conversation.queue("Second", attachments: [])
    conversation.deliver(second, editing: nil, applying: nil, after: nil, steps: steps(record))
    await conversation.sending?.value

    #expect(returned == ["First", "Second"])
    #expect(conversation.sent.isEmpty)
    // The conversation was not taken back, so the draft still edits the turn.
    #expect(conversation.edit?.turn == turn)
    #expect(conversation.rewinding == nil)
  }

  @Test func editQueuedTakesBackOnlyThePromptsTheCLIStillHolds() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let conversation = makeConversation(try await makeWorkspace())
    let session = try await started(conversation).get()

    // The fake CLI's "hold" turn runs on, so the prompt after it waits in the CLI's queue.
    for text in ["hold", "Waiting"] {
      let (prompt, edited) = conversation.queue(text, attachments: [])
      conversation.deliver(prompt, editing: edited, applying: nil, after: conversation.starting, steps: steps())
    }

    let running = try #require(conversation.sent.first)
    var returned: [String] = []

    // The cancels go out in the order the prompts were sent, so the running one is refused before the waiting one comes back.
    conversation.editQueued(returned: { returned.append($0.text) }, failed: { error in Issue.record("Failed: \(error)") })
    try await until { returned == ["Waiting"] }
    #expect(returned == ["Waiting"])
    #expect(conversation.sent == [running])

    await session.live?.close()
  }

  @Test func stoppedSessionTakesPicksUntilAPromptIsOnItsWay() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let conversation = makeConversation(try await makeWorkspace())
    #expect(!conversation.canPick)
    #expect(!conversation.canSwitchProvider)

    let session = try await started(conversation).get()
    try await until { session.live?.initializeInfo != nil }
    #expect(!conversation.awaitsLaunch)
    #expect(conversation.canPick)
    #expect(conversation.canSwitchProvider)

    let stopped = try attached([])
    #expect(stopped.awaitsLaunch)
    #expect(stopped.canPick)
    #expect(!stopped.canSwitchProvider)

    _ = stopped.queue("Hello", attachments: [])
    #expect(!stopped.canPick)

    await session.live?.close()
  }
}
