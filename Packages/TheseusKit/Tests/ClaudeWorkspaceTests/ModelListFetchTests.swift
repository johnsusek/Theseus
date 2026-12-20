import ClaudeWorkspace
import Foundation
import Synchronization
import Testing

struct ModelListFetchTests {
  /// Serves fixture bodies by request path; any other path answers 404. Keeps every request it saw.
  final class FakeServer: Sendable {
    let routes: [String: Data]
    let requests = Mutex<[URLRequest]>([])

    init(_ routes: [String: String]) throws {
      self.routes = try routes.mapValues { name in
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/ModelLists"))
        return try Data(contentsOf: url)
      }
    }

    var load: ModelListFetch.Load {
      { request in
        self.requests.withLock { $0.append(request) }
        let url = try #require(request.url)
        let body = self.routes[url.path()]
        let response = try #require(HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil))
        return (body ?? Data(), response)
      }
    }
  }

  @Test func lmStudioListMergesItsDetails() async throws {
    let server = try FakeServer(["/v1/models": "lmstudio-v1-models", "/api/v0/models": "lmstudio-api-v0-models"])
    let models = try await ModelListFetch.models(of: ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://192.168.0.224:1234"))), apiKey: nil, load: server.load)

    #expect(models == [ServerModel(id: "qwen/qwen3.8-27b", contextTokens: 32768, images: true)])
    #expect(server.requests.withLock { $0.allSatisfy { $0.value(forHTTPHeaderField: "x-api-key") == nil && $0.value(forHTTPHeaderField: "Authorization") == nil } })
  }

  @Test func plainListLeavesDetailsUnknown() async throws {
    let server = try FakeServer(["/api/v1/models": "plain-v1-models"])
    let hosted = ModelServer(name: "OpenRouter", baseURL: try #require(URL(string: "https://openrouter.ai/api")), auth: .bearer)
    let models = try await ModelListFetch.models(of: hosted, apiKey: "secret", load: server.load)

    #expect(models == [ServerModel(id: "claude-sonnet-4-5"), ServerModel(id: "claude-haiku-4-5")])
    let first = try #require(server.requests.withLock { $0.first })
    #expect(first.url?.absoluteString == "https://openrouter.ai/api/v1/models")
    #expect(first.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
    #expect(first.value(forHTTPHeaderField: "x-api-key") == nil)
  }

  @Test func apiKeyGoesInItsHeader() async throws {
    let server = try FakeServer(["/v1/models": "plain-v1-models"])
    _ = try await ModelListFetch.models(of: ModelServer(name: "Proxy", baseURL: try #require(URL(string: "http://localhost:8080"))), apiKey: "secret", load: server.load)

    #expect(server.requests.withLock { $0.allSatisfy { $0.value(forHTTPHeaderField: "x-api-key") == "secret" && $0.value(forHTTPHeaderField: "Authorization") == nil } })
  }

  @Test func failedListThrowsItsURLAndStatus() async throws {
    let server = try FakeServer([:])
    let address = try #require(URL(string: "http://localhost:1234"))

    await #expect(throws: ModelListFetch.Failure(url: address.appending(path: "v1/models"), status: 404)) {
      try await ModelListFetch.models(of: ModelServer(name: "Gone", baseURL: address), apiKey: nil, load: server.load)
    }
  }
}
