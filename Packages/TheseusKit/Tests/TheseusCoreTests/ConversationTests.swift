import ClaudeEngine
@testable import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore

@MainActor
struct ConversationTests {
  struct Declined: Error {}

  final class Trust {
    var allows = false
  }

  let root = URL.temporaryDirectory.appending(path: "ConversationTests-\(UUID())")
  var project: URL { root.appending(path: "project") }

  func makeWorkspace() async throws -> Workspace {
    let fixture = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "ClaudeWorkspaceTests/Fixtures/fake_claude.py")
    let installation = ClaudeInstallation(executable: fixture, searchPath: "/usr/bin:/bin")
    let workspace = Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: root.appending(path: "projects"), sessionsDirectory: root.appending(path: "sessions"), desktopSessionsDirectory: root.appending(path: "desktop"), installation: installation)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root.appending(path: "projects"), withIntermediateDirectories: true)
    try await workspace.reload()
    return workspace
  }

  func makeConversation(_ workspace: Workspace, in folder: URL? = nil, authorize: @escaping Workspace.LaunchAuthorization = { _ in }) -> Conversation {
    Conversation(workspace: workspace, project: folder ?? project, configure: { _ in }, authorize: authorize, worktreeKept: { kept in Issue.record("Kept \(kept.path.path)") })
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
    let conversation = makeConversation(try await makeWorkspace()) { _ in
      asked += 1

      if asked == 1 { try await Task.sleep(for: .milliseconds(300)) }
    }

    conversation.start { _, generation in settled.append(generation) }
    let first = try #require(conversation.starting)
    let second = try await started(conversation).get()
    let replaced = try await first.value
    // The replaced start's own wait on its process ends after this one's.
    try await Task.sleep(for: .milliseconds(100))

    #expect(settled.isEmpty)
    #expect(conversation.generation == 2)
    #expect(conversation.session === second)
    #expect(replaced !== second)

    await replaced.live?.close()
    await second.live?.close()
  }

  @Test func closingBeforeTheFirstPromptDiscardsTheSession() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try await makeWorkspace()
    let conversation = makeConversation(workspace)
    let session = try await started(conversation).get()

    conversation.close(after: nil)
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
    let sending = Task<Void, Never> { conversation.hasSent = true }

    await conversation.close(after: sending).value

    #expect(!conversation.isBlank)
    #expect(workspace.session(session.id) === session)
    #expect(session.live?.isRunning == true)

    await session.live?.close()
  }

  @Test func existingSessionCountsAsSentAndNeedsNoStart() async throws {
    let workspace = Workspace(recordsDirectory: root.appending(path: "records"))
    let conversation = makeConversation(workspace)
    let session = Session(id: "existing", workingDirectory: project, updatedAt: .now)

    conversation.attach(session)

    #expect(conversation.session === session)
    #expect(conversation.hasSent)
    #expect(!conversation.isBlank)
    #expect(!conversation.needsStart)
    #expect(try await conversation.starting?.value === session)
  }

  @Test func worktreeAndProviderReachTheNextLaunch() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = try await makeWorkspace()
    workspace.modelServers = ModelServerStore(listURL: root.appending(path: "model-servers.json"), cacheDirectory: root.appending(path: "Model Lists"))
    let conversation = makeConversation(workspace)
    let first = try await started(conversation).get()

    conversation.toggleWorktree()
    let worktree = try #require(conversation.worktree)
    #expect(worktree.wholeMatch(of: /theseus-[0-9a-f]{8}/) != nil)
    #expect(conversation.session == nil)
    try await until { workspace.session(first.id) == nil && first.live?.isRunning != true }
    #expect(workspace.session(first.id) == nil)

    let second = try await started(conversation).get()
    #expect(try await launchFlags(second).contains("--worktree \(worktree)"))

    // No server in Settings has this id, so the launch that got the custom model refuses it.
    let model = CustomModelRef(serverId: UUID(), modelId: "model")
    conversation.switchProvider(to: model)
    #expect(conversation.customModel == model)
    #expect(conversation.worktree != worktree)

    guard case .failure(let error) = await started(conversation), case .serverMissing(let missing) = error as? CustomModelLaunch.Failure else {
      Issue.record("The launch did not get the custom model.")
      return
    }

    #expect(missing == model)

    conversation.switchProvider(to: nil)
    let renamed = try #require(conversation.worktree)
    let third = try await started(conversation).get()
    #expect(third.customModel == nil)
    #expect(try await launchFlags(third).contains("--worktree \(renamed)"))

    conversation.toggleWorktree()
    #expect(conversation.worktree == nil)

    let fourth = try await started(conversation).get()
    #expect(try await !launchFlags(fourth).contains("--worktree"))

    await fourth.live?.close()
  }

  @Test func onlyAGitProjectCanUseAWorktree() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    let workspace = Workspace(recordsDirectory: root.appending(path: "records"))
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    #expect(!makeConversation(workspace).canUseWorktree)

    try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
    #expect(makeConversation(workspace).canUseWorktree)
    #expect(!makeConversation(workspace, in: workspace.scratchDirectory).canUseWorktree)
  }
}
