import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

/// Runs a turn with the installed CLI on a custom model server. Opt in with CUSTOM_MODEL_LIVE_URL, such as http://192.168.0.224:1234;
/// CUSTOM_MODEL_LIVE_MODEL picks the model (qwen/qwen3.8-27b when unset). Local models are slow, so a turn may take minutes.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["CUSTOM_MODEL_LIVE_URL"] != nil), .timeLimit(.minutes(10)))
struct CustomModelLiveTests {
  let environment = ProcessInfo.processInfo.environment
  let root = FileManager.default.temporaryDirectory.appending(path: "custom-model-live-\(UUID().uuidString)")

  @Test func leanConversationGetsAReplyFromTheModel() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let repo = root.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    let modelId = environment["CUSTOM_MODEL_LIVE_MODEL"] ?? "qwen/qwen3.8-27b"
    let url = try #require(environment["CUSTOM_MODEL_LIVE_URL"])
    let server = ModelServer(name: "Live", baseURL: try #require(URL(string: url)), contextTokens: 32_768)
    let workspace = Workspace(recordsDirectory: root.appending(path: "records"), projectsDirectory: root.appending(path: "projects"))
    workspace.modelServers = ModelServerStore(listURL: root.appending(path: "model-servers.json"), cacheDirectory: root.appending(path: "Model Lists"))
    try workspace.modelServers.save([server])

    let session = try await workspace.start(in: repo, customModel: CustomModelRef(serverId: server.id, modelId: modelId))
    let live = try #require(session.live)
    #expect(live.model == modelId)
    #expect(live.initializeInfo != nil)

    let clock = ContinuousClock()
    let started = clock.now
    try await live.send("Reply with the single word pong and nothing else.")

    while live.isRunning && session.transcript.turns.last?.status != .completed && clock.now - started < .seconds(540) {
      try await Task.sleep(for: .seconds(1))
    }

    let result = try #require(session.transcript.turns.last?.result)
    print("Custom model replied in \(clock.now - started): \(result.result ?? "nil"), issues \(live.issues)")
    #expect(!result.isError)
    #expect(result.result?.lowercased().contains("pong") == true)
    #expect(workspace.planUsage == nil)
    try await workspace.close(session)
  }
}
