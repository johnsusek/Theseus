import Foundation
import Subprocess

/// Lists the account's hosted artifacts with the Claude Code sign-in from the Keychain.
/// The token is read for each fetch and never kept, logged or refreshed: a refresh rotates the refresh token the CLI holds and can sign it out.
enum ArtifactsClient {
  static func fetch() async throws(ArtifactsFailure) -> [ArtifactRow] {
    let token = try await accessToken()

    do {
      return try await fetchAllArtifacts { rel, pageToken in try await page(rel: rel, pageToken: pageToken, token: token) }
    } catch let failure as ArtifactsFailure {
      throw failure
    } catch {
      throw .other(error.localizedDescription)
    }
  }

  /// Read through `security`, which created the item, so macOS asks nothing; `SecItemCopyMatching` from Theseus would raise an access prompt.
  private static func accessToken() async throws(ArtifactsFailure) -> String {
    struct Stored: Decodable { struct OAuth: Decodable { let accessToken: String }; let claudeAiOauth: OAuth }

    guard let found = try? await run(.path("/usr/bin/security"), arguments: ["find-generic-password", "-s", "Claude Code-credentials", "-w"], output: .string(limit: 1 << 16), error: .string(limit: 1 << 12)) else { throw .notSignedIn("") }

    guard found.terminationStatus.isSuccess else { throw .notSignedIn(found.standardError.trimmingCharacters(in: .whitespacesAndNewlines)) }

    guard let stored = try? JSONDecoder().decode(Stored.self, from: Data(found.standardOutput.utf8)) else { throw .notSignedIn("") }

    return stored.claudeAiOauth.accessToken
  }

  private static func page(rel: String, pageToken: String?, token: String) async throws -> ArtifactListPage {
    var components = URLComponents(string: "https://api.anthropic.com/api/frame/artifacts")
    var query = [URLQueryItem(name: "rel", value: rel), URLQueryItem(name: "kind", value: "page,document"), URLQueryItem(name: "sort", value: "last_viewed"), URLQueryItem(name: "limit", value: "100")]

    if let pageToken { query.append(URLQueryItem(name: "page_token", value: pageToken)) }

    components?.queryItems = query

    guard let url = components?.url else { throw ArtifactsFailure.other(rel) }

    var request = URLRequest(url: url, timeoutInterval: 20)

    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    // Without X-Frame-CP the path answers 404.
    request.setValue("go", forHTTPHeaderField: "X-Frame-CP")
    request.setValue("code", forHTTPHeaderField: "X-Frame-Surface")
    request.setValue("cli", forHTTPHeaderField: "X-Frame-Platform")

    let (body, response) = try await URLSession.shared.data(for: request)

    if let failure = ArtifactsFailure(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: body) { throw failure }

    return try ArtifactListPage.decode(body)
  }
}
