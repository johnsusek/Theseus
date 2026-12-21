import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore

extension ModelServerStore {
  /// A store whose list and cached models are in `root`, for tests.
  static func inside(_ root: URL) -> ModelServerStore { ModelServerStore(listURL: root.appending(path: "model-servers.json"), cacheDirectory: root.appending(path: "Model Lists")) }
}

struct ModelServerTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "model-servers-\(UUID().uuidString)")
  var store: ModelServerStore { .inside(root) }

  @Test func serversRoundTripThroughTheStore() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    #expect(try store.servers().isEmpty)

    let local = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://192.168.0.224:1234")))
    let hosted = ModelServer(name: "OpenRouter", baseURL: try #require(URL(string: "https://openrouter.ai/api")), auth: .bearer, contextTokens: 200_000, outputTokens: 32_000, lean: false, images: true)
    try store.save([local, hosted])

    #expect(try store.servers() == [local, hosted])
    #expect(local.lean && !local.images && local.auth == .apiKey)
  }

  @Test func serverDecodesFromItsJSON() throws {
    let json = #"{"id": "5B1F6C2E-3D4A-4C8B-9E2F-1A2B3C4D5E6F", "name": "LM Studio", "baseURL": "http://localhost:1234", "auth": "bearer", "contextTokens": 32768, "lean": true, "images": false}"#
    let server = try JSONDecoder().decode(ModelServer.self, from: Data(json.utf8))

    #expect(server.auth == .bearer)
    #expect(server.contextTokens == 32768)
    #expect(server.outputTokens == nil)
    #expect(server.baseURL.absoluteString == "http://localhost:1234")
  }

  @Test func modelListsCachePerServer() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let server = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://localhost:1234")))
    let other = UUID()
    let models = [ServerModel(id: "qwen/qwen3.8-27b", contextTokens: 32768, images: true), ServerModel(id: "plain")]
    try store.save([server])
    try store.cache(models, of: server.id)

    #expect(try store.cachedModels(of: server.id) == models)
    #expect(try store.cachedModels(of: other) == nil)

    try store.remove(server.id)
    #expect(try store.servers().isEmpty)
    #expect(try store.cachedModels(of: server.id) == nil)
  }

  @Test func imagesComeFromTheModelElseTheServer() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let server = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://localhost:1234")), images: true)
    try store.save([server])
    try store.cache([ServerModel(id: "vlm", images: true), ServerModel(id: "llm", images: false), ServerModel(id: "unknown")], of: server.id)

    #expect(try store.takesImages(CustomModelRef(serverId: server.id, modelId: "vlm")))
    #expect(try !store.takesImages(CustomModelRef(serverId: server.id, modelId: "llm")))
    #expect(try store.takesImages(CustomModelRef(serverId: server.id, modelId: "unknown")))
    #expect(try store.takesImages(CustomModelRef(serverId: server.id, modelId: "unlisted")))
    let gone = CustomModelRef(serverId: UUID(), modelId: "vlm")
    #expect(throws: CustomModelLaunch.Failure.serverMissing(gone)) { try store.takesImages(gone) }
  }

  @Test func launchesMatchTheServerThatListsTheModel() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let first = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://localhost:1234")), contextTokens: 32_768)
    let second = ModelServer(name: "OpenRouter", baseURL: try #require(URL(string: "https://openrouter.ai/api")), contextTokens: 200_000)
    try store.save([first, second])
    try store.cache([ServerModel(id: "qwen"), ServerModel(id: "shared")], of: first.id)
    try store.cache([ServerModel(id: "gpt"), ServerModel(id: "shared")], of: second.id)

    #expect(try store.match(modelId: "qwen") == CustomModelRef(serverId: first.id, modelId: "qwen"))
    #expect(try store.match(modelId: "unlisted") == nil)
    #expect(throws: CustomModelLaunch.Failure.modelAmbiguous("shared")) { try store.match(modelId: "shared") }

    var options = SessionOptions(workingDirectory: root)
    try store.apply(CustomModelRef(serverId: second.id, modelId: "gpt"), to: &options)
    #expect(options.model == "gpt")
    #expect(options.settings?.contains("https://openrouter.ai/api") == true)

    let gone = CustomModelRef(serverId: UUID(), modelId: "qwen")
    #expect(throws: CustomModelLaunch.Failure.serverMissing(gone)) { try store.apply(gone, to: &options) }
  }

  @Test func localNetworkServersArePrivateAddresses() throws {
    let hosts = ["http://192.168.0.224:1234": true, "http://10.0.0.5": true, "http://172.20.1.1": true, "http://studio.local:1234": true, "http://[fe80::1]:1234": true,
                 "http://studio.lan:1234": true, "http://studio:1234": true, "http://100.101.102.103:1234": true, "http://studio.tail1234.ts.net": true,
                 "http://localhost:1234": false, "http://127.0.0.1:1234": false, "https://openrouter.ai/api": false, "http://172.32.0.1": false, "http://100.128.0.1": false]

    for (url, expected) in hosts { #expect(ModelServer(name: "Server", baseURL: try #require(URL(string: url))).isOnLocalNetwork == expected, "\(url)") }
  }

  @Test func customModelRefRoundTrips() throws {
    let ref = CustomModelRef(serverId: UUID(), modelId: "qwen/qwen3.8-27b")
    #expect(try JSONDecoder().decode(CustomModelRef.self, from: JSONEncoder().encode(ref)) == ref)
  }
}
