import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Synchronization
import Testing
import TheseusCore

extension ModelServerCatalog {
  /// A catalog whose list and cached models are in `root`, for tests. Its fetches fail unless `load` answers them.
  static func inside(_ root: URL, load: @escaping ModelListFetch.Load = { _ in throw URLError(.cannotConnectToHost) }) -> ModelServerCatalog {
    ModelServerCatalog(listURL: root.appending(path: "model-servers.json"), cacheDirectory: root.appending(path: "Model Lists"), load: load)
  }
}

/// Answers each request whose path `bodies` has with that JSON, and any other with 404.
private func serving(_ bodies: [String: String]) -> ModelListFetch.Load {
  { request in
    let url = try #require(request.url)
    let body = bodies[url.path()]
    let response = try #require(HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil))
    return (Data((body ?? "").utf8), response)
  }
}

/// A `/v1/models` answer listing `ids`.
private func list(_ ids: String...) -> String { #"{"data": ["# + ids.map { #"{"id": "\#($0)"}"# }.joined(separator: ", ") + "]}" }

@MainActor
struct ModelServerCatalogTests {
  let root = FileManager.default.temporaryDirectory.appending(path: "model-servers-\(UUID().uuidString)")

  func until(_ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)

    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }

    #expect(condition())
  }

  @Test func serversSaveInPlaceAndReadBack() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let catalog = ModelServerCatalog.inside(root)
    #expect(catalog.servers.isEmpty)
    #expect(catalog.serversError == nil)

    var local = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://192.168.0.224:1234")))
    let hosted = ModelServer(name: "OpenRouter", baseURL: try #require(URL(string: "https://openrouter.ai/api")), auth: .bearer, contextTokens: 200_000, outputTokens: 32_000, lean: false, images: true)
    try catalog.save(local)
    try catalog.save(hosted)
    local.name = "Studio"
    try catalog.save(local)

    #expect(catalog.servers == [local, hosted])
    #expect(ModelServerCatalog.inside(root).servers == [local, hosted])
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

  @Test func fetchedModelsAreCachedForTheNextLaunch() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let catalog = ModelServerCatalog.inside(root, load: serving(["/v1/models": list("qwen", "plain")]))
    let server = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://localhost:1234")))
    let unfetched = ModelServer(name: "Proxy", baseURL: try #require(URL(string: "http://localhost:8080")))
    try catalog.save(server)
    #expect(catalog.models[server.id] == nil)

    catalog.fetch(server.id)
    try await until { catalog.models[server.id] != nil }
    try catalog.save(unfetched)

    let models = [ServerModel(id: "qwen"), ServerModel(id: "plain")]
    #expect(catalog.models[server.id] == models)
    #expect(catalog.failures[server.id] == nil)
    #expect(catalog.listedModels == models.map { CustomModelRef(serverId: server.id, modelId: $0.id) })
    let reread = ModelServerCatalog.inside(root)
    #expect(reread.models[server.id] == models)
    #expect(reread.models[unfetched.id] == nil)
    #expect(reread.cacheErrors.isEmpty)

    try catalog.remove(server.id)
    #expect(catalog.servers == [unfetched])
    #expect(catalog.models[server.id] == nil)
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Model Lists/\(server.id.uuidString).json").path))
  }

  @Test func failedFetchShowsUntilOneSucceeds() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    final class Gate: Sendable { let isOpen = Mutex(false) }
    let gate = Gate()
    let answer = serving(["/v1/models": list("qwen")])
    let catalog = ModelServerCatalog.inside(root) { request in
      guard gate.isOpen.withLock({ $0 }) else { throw URLError(.cannotConnectToHost) }

      return try await answer(request)
    }
    let server = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://localhost:1234")))
    try catalog.save(server)

    catalog.fetch(server.id)
    try await until { catalog.failures[server.id] != nil }
    #expect(catalog.failures[server.id] is URLError)
    #expect(catalog.models[server.id] == nil)

    gate.isOpen.withLock { $0 = true }
    catalog.fetch(server.id)
    try await until { catalog.models[server.id] != nil }
    #expect(catalog.failures[server.id] == nil)
    #expect(catalog.models[server.id] == [ServerModel(id: "qwen")])
  }

  @Test func imagesComeFromTheModelElseTheServer() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let details = #"{"data": [{"id": "vlm", "type": "vlm"}, {"id": "llm", "type": "llm", "loaded_context_length": 8192}, {"id": "unknown"}]}"#
    let catalog = ModelServerCatalog.inside(root, load: serving(["/v1/models": list("vlm", "llm", "unknown"), "/api/v0/models": details]))
    let server = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://localhost:1234")), images: true)
    try catalog.save(server)
    catalog.fetch(server.id)
    try await until { catalog.models[server.id] != nil }

    let fetched = [ServerModel(id: "vlm", images: true), ServerModel(id: "llm", contextTokens: 8192, images: false), ServerModel(id: "unknown")]
    #expect(catalog.models[server.id] == fetched)
    #expect(ModelServerCatalog.inside(root).models[server.id] == fetched)
    #expect(try catalog.takesImages(CustomModelRef(serverId: server.id, modelId: "vlm")))
    #expect(try !catalog.takesImages(CustomModelRef(serverId: server.id, modelId: "llm")))
    #expect(try catalog.takesImages(CustomModelRef(serverId: server.id, modelId: "unknown")))
    #expect(try catalog.takesImages(CustomModelRef(serverId: server.id, modelId: "unlisted")))
    let gone = CustomModelRef(serverId: UUID(), modelId: "vlm")
    #expect(throws: CustomModelLaunch.Failure.serverMissing(gone)) { try catalog.takesImages(gone) }
  }

  @Test func launchesMatchTheServerThatListsTheModel() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let catalog = ModelServerCatalog.inside(root, load: serving(["/v1/models": list("qwen", "shared"), "/api/v1/models": list("gpt", "shared")]))
    let first = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://localhost:1234")), contextTokens: 32_768)
    let second = ModelServer(name: "OpenRouter", baseURL: try #require(URL(string: "https://openrouter.ai/api")), contextTokens: 200_000)
    try catalog.save(first)
    try catalog.save(second)
    catalog.fetchAll()
    try await until { catalog.models[first.id] != nil && catalog.models[second.id] != nil }

    #expect(try catalog.match(modelId: "qwen") == CustomModelRef(serverId: first.id, modelId: "qwen"))
    #expect(try catalog.match(modelId: "unlisted") == nil)
    #expect(throws: CustomModelLaunch.Failure.modelAmbiguous("shared")) { try catalog.match(modelId: "shared") }

    var options = SessionOptions(workingDirectory: root)
    try catalog.apply(CustomModelRef(serverId: second.id, modelId: "gpt"), to: &options)
    #expect(options.model == "gpt")
    #expect(options.settings?.contains("https://openrouter.ai/api") == true)

    let gone = CustomModelRef(serverId: UUID(), modelId: "qwen")
    #expect(throws: CustomModelLaunch.Failure.serverMissing(gone)) { try catalog.apply(gone, to: &options) }
  }

  @Test func unreadableListRefusesSavesAndReadsAgainOnceGood() throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appending(path: "model-servers.json")
    try Data("not json".utf8).write(to: file)
    let catalog = ModelServerCatalog.inside(root)
    let server = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://localhost:1234")), contextTokens: 32_768)
    let ref = CustomModelRef(serverId: server.id, modelId: "qwen")
    var options = SessionOptions(workingDirectory: root)

    #expect(catalog.serversError != nil)
    #expect(catalog.servers.isEmpty)
    #expect(throws: DecodingError.self) { try catalog.apply(ref, to: &options) }
    #expect(throws: DecodingError.self) { try catalog.match(modelId: "qwen") }
    #expect(throws: DecodingError.self) { try catalog.takesImages(ref) }
    #expect(throws: DecodingError.self) { try catalog.save(server) }
    #expect(throws: DecodingError.self) { try catalog.remove(server.id) }
    #expect(try Data(contentsOf: file) == Data("not json".utf8))

    try JSONEncoder().encode([server]).write(to: file)
    try catalog.apply(ref, to: &options)
    #expect(catalog.serversError == nil)
    #expect(catalog.servers == [server])
    #expect(options.model == "qwen")
  }

  @Test func unreadableCacheFailsLaunchesUntilAFetchRewritesIt() async throws {
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
    let first = ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://localhost:1234")), contextTokens: 32_768)
    let second = ModelServer(name: "Proxy", baseURL: try #require(URL(string: "http://localhost:8080")), contextTokens: 32_768)
    try ModelServerCatalog.inside(root).save(first)
    try ModelServerCatalog.inside(root).save(second)
    let cacheDirectory = root.appending(path: "Model Lists")
    try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    try Data("not json".utf8).write(to: cacheDirectory.appending(path: "\(first.id.uuidString).json"))

    let catalog = ModelServerCatalog.inside(root, load: serving(["/v1/models": list("qwen")]))
    let ref = CustomModelRef(serverId: first.id, modelId: "qwen")
    var options = SessionOptions(workingDirectory: root)
    #expect(catalog.cacheErrors[first.id] is DecodingError)
    #expect(catalog.failures.isEmpty)
    #expect(throws: DecodingError.self) { try catalog.match(modelId: "qwen") }
    #expect(throws: DecodingError.self) { try catalog.apply(ref, to: &options) }
    #expect(throws: DecodingError.self) { try catalog.takesImages(ref) }
    try catalog.apply(CustomModelRef(serverId: second.id, modelId: "qwen"), to: &options)

    catalog.fetch(first.id)
    try await until { catalog.cacheErrors[first.id] == nil }
    #expect(try catalog.match(modelId: "qwen") == ref)
    try catalog.apply(ref, to: &options)
    #expect(try !catalog.takesImages(ref))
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
