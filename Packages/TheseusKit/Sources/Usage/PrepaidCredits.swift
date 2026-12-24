import Foundation
import Subprocess
import Synchronization

/// The purchased usage credits balance, which the CLI's `get_usage` leaves out (its `spend.balance` is null). Read from the
/// OAuth `prepaid/credits` endpoint with the Claude Code sign-in from the Keychain.
/// The token is read for each fetch and never kept, logged or refreshed: a refresh rotates the refresh token the CLI holds and can sign it out.
public enum PrepaidCredits {
  /// Why the balance did not read.
  public enum Failure: Error, LocalizedError {
    /// The Keychain has no Claude Code sign-in; the value is what `security` printed.
    case notSignedIn(String)
    /// An endpoint answered with this HTTP status instead of 200.
    case status(Int)

    public var errorDescription: String? {
      switch self {
      case .notSignedIn(let message): "No Claude Code sign-in in the Keychain \(message)"
      case .status(let code): "prepaid/credits answered \(code)"
      }
    }
  }

  private struct Amount: Decodable {
    let amountMinor: Double
    let exponent: Double
    var value: Double { amountMinor / pow(10, exponent) }

    private enum CodingKeys: String, CodingKey {
      case amountMinor = "amount_minor", exponent
    }
  }

  private struct Reply: Decodable {
    struct Balance: Decodable { let credits: Amount }
    let balance: Balance
  }

  private struct Profile: Decodable {
    struct Organization: Decodable { let uuid: String }
    let organization: Organization
  }

  /// The signed-in account's organization id, fetched again when the credits endpoint refuses it.
  private static let organization = Mutex<String?>(nil)

  /// Credits left to spend, such as 81.13.
  public static func balance() async throws -> Double {
    let token = try await accessToken()

    if let cached = organization.withLock({ $0 }) {
      do {
        return try await credits(cached, token: token)
      } catch Failure.status {
        // The CLI may have signed in to another account since the id was fetched.
        organization.withLock { $0 = nil }
      }
    }

    let fetched = try await get("https://api.anthropic.com/api/oauth/profile", token: token, as: Profile.self).organization.uuid
    organization.withLock { $0 = fetched }
    return try await credits(fetched, token: token)
  }

  private static func credits(_ organization: String, token: String) async throws -> Double {
    try await get("https://api.anthropic.com/api/oauth/organizations/\(organization)/prepaid/credits", token: token, as: Reply.self).balance.credits.value
  }

  /// Read through `security`, which created the item, so macOS asks nothing; `SecItemCopyMatching` would raise an access prompt.
  private static func accessToken() async throws -> String {
    struct Stored: Decodable { struct OAuth: Decodable { let accessToken: String }; let claudeAiOauth: OAuth }
    let found = try await run(.path("/usr/bin/security"), arguments: ["find-generic-password", "-s", "Claude Code-credentials", "-w"], output: .string(limit: 1 << 16), error: .string(limit: 1 << 12))
    guard found.terminationStatus.isSuccess else { throw Failure.notSignedIn(found.standardError) }

    return try JSONDecoder().decode(Stored.self, from: Data(found.standardOutput.utf8)).claudeAiOauth.accessToken
  }

  private static func get<Value: Decodable>(_ address: String, token: String, as type: Value.Type) async throws -> Value {
    guard let url = URL(string: address) else { throw URLError(.badURL) }

    var request = URLRequest(url: url, timeoutInterval: 20)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    let (body, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else { throw Failure.status(status) }

    return try JSONDecoder().decode(type, from: body)
  }
}
