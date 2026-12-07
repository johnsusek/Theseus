import ClaudeEngine
import Foundation
import Subprocess
import System

/// Lists the account's hosted artifacts with the Claude Code sign-in from the Keychain.
/// The token is read for each fetch and never kept or logged. Theseus never refreshes it itself, since a refresh rotates the refresh token
/// the CLI holds and two programs refreshing can sign the CLI out; an expired token is renewed by the CLI.
enum ArtifactsClient {
  static func fetch() async throws(ArtifactsFailure) -> [ArtifactRow] {
    do {
      return try await fetchOnce()
    } catch .signInExpired {
      await renewSignIn()
      return try await fetchOnce()
    }
  }

  /// `/usage` makes the CLI call the API without a model turn, which refreshes and stores an expired token. No session is saved and no
  /// settings are read, so nothing shows up in History and no hooks run. Failures are only logged: the retry that follows reports them.
  private static func renewSignIn() async {
    do {
      let installation = try await ClaudeInstallation.locate()
      let arguments: Arguments = ["-p", "/usage", "--no-session-persistence", "--setting-sources", ""]

      let renewed = try await withThrowingTaskGroup(of: Bool.self) { group in
        group.addTask {
          let result = try await run(.path(FilePath(installation.executable.path)), arguments: arguments, environment: .inherit.updating(["PATH": installation.searchPath]), workingDirectory: FilePath(FileManager.default.temporaryDirectory.path), output: .discarded, error: .string(limit: 1 << 12))

          if !result.terminationStatus.isSuccess { log.error("claude -p /usage failed while renewing the sign-in: \(result.standardError, privacy: .public)") }

          return result.terminationStatus.isSuccess
        }

        group.addTask {
          try await Task.sleep(for: .seconds(30))
          log.error("claude -p /usage took over 30 seconds while renewing the sign-in")
          return false
        }

        defer { group.cancelAll() }
        return try await group.next() ?? false
      }

      if renewed { log.info("Renewed the Claude Code sign-in for the artifact list") }
    } catch {
      log.error("Could not run claude to renew the sign-in: \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func fetchOnce() async throws(ArtifactsFailure) -> [ArtifactRow] {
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
