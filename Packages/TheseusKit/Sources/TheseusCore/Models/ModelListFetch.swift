import Foundation

/// Lists a server's models from `GET /v1/models`, filled in from LM Studio's `GET /api/v0/models` when the server answers it.
public enum ModelListFetch {
  /// Answers one request, as `URLSession.data(for:)` does; tests pass their own.
  public typealias Load = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  /// `/v1/models` answered with something other than 200.
  public struct Failure: Error, Sendable, Equatable {
    /// The request that failed.
    public let url: URL
    /// The HTTP status, or 0 when the response was not HTTP.
    public let status: Int

    /// Makes a failure for `url` with `status`.
    public init(url: URL, status: Int) {
      self.url = url
      self.status = status
    }
  }

  /// The server's models, with context size and image support where LM Studio reports them. Throws ``Failure`` when
  /// `/v1/models` answers with a status other than 200.
  public static func models(of server: ModelServer, apiKey: String?, load: Load = { try await URLSession.shared.data(for: $0) }) async throws -> [ServerModel] {
    let listed = try await get(server.baseURL.appending(path: "v1/models"), server: server, apiKey: apiKey, load: load)
    let ids = try JSONDecoder().decode(List<Listed>.self, from: listed).data.map(\.id)
    var details: [String: Detail] = [:]

    do {
      let answer = try await get(server.baseURL.appending(path: "api/v0/models"), server: server, apiKey: apiKey, load: load)
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      details = try Dictionary(decoder.decode(List<Detail>.self, from: answer).data.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    } catch {
      // Servers other than LM Studio have no /api/v0, so a miss here leaves the fields unknown.
    }

    return ids.map { id in
      let detail = details[id]
      return ServerModel(id: id, contextTokens: detail?.loadedContextLength, images: detail?.type.flatMap { ["vlm": true, "llm": false][$0] })
    }
  }

  private static func get(_ url: URL, server: ModelServer, apiKey: String?, load: Load) async throws -> Data {
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

    if let apiKey, !apiKey.isEmpty {
      switch server.auth {
      case .apiKey: request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
      case .bearer: request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
      }
    }

    let (body, response) = try await load(request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else { throw Failure(url: url, status: status) }

    return body
  }

  private struct List<Item: Decodable>: Decodable { let data: [Item] }
  private struct Listed: Decodable { let id: String }
  private struct Detail: Decodable { let id: String; let type: String?; let loadedContextLength: Int? }
}
