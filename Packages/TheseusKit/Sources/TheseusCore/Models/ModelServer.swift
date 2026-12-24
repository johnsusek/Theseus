import Foundation

/// A server with an Anthropic-compatible API, such as LM Studio or OpenRouter, whose models a conversation can run on instead of Claude.
/// Its API key is kept in the Keychain under its id, never here.
public struct ModelServer: Codable, Sendable, Hashable, Identifiable {
  /// How the API key reaches the server.
  public enum Auth: String, Codable, Sendable, Hashable {
    /// The `x-api-key` header.
    case apiKey
    /// `Authorization: Bearer`, which OpenRouter uses.
    case bearer
  }

  public var id: UUID
  /// The picker's group title, such as "LM Studio".
  public var name: String
  /// The API's root, which `v1/messages` and `v1/models` are appended to.
  public var baseURL: URL
  /// How the API key is sent.
  public var auth: Auth
  /// The context window of models whose own is unknown.
  public var contextTokens: Int?
  /// The most tokens a reply may take; nil for a quarter of the context, at most 32,000.
  public var outputTokens: Int?
  /// Launches with the CLI's small tool set and none of this app's extras, for local models with small contexts.
  public var lean: Bool
  /// Whether models whose own type is unknown take images.
  public var images: Bool

  /// Makes a server entry; a new one is lean and takes no images unless told otherwise.
  public init(id: UUID = UUID(), name: String, baseURL: URL, auth: Auth = .apiKey, contextTokens: Int? = nil, outputTokens: Int? = nil, lean: Bool = true, images: Bool = false) {
    self.id = id
    self.name = name
    self.baseURL = baseURL
    self.auth = auth
    self.contextTokens = contextTokens
    self.outputTokens = outputTokens
    self.lean = lean
    self.images = images
  }

  /// The server is at a private, link-local or CGNAT (Tailscale) address, or a LAN name such as `studio`, `studio.local` or
  /// `studio.lan`, which macOS lets Theseus reach only with Local Network access.
  public var isOnLocalNetwork: Bool {
    guard let host = baseURL.host(percentEncoded: false)?.lowercased(), host != "localhost" else { return false }

    if host.contains(":") { return host.hasPrefix("fe8") || host.hasPrefix("fe9") || host.hasPrefix("fea") || host.hasPrefix("feb") || host.hasPrefix("fc") || host.hasPrefix("fd") }

    let labels = host.split(separator: ".")
    let octets = labels.compactMap { Int($0) }

    guard octets.count == 4 else {
      return labels.count == 1 || [".local", ".lan", ".home", ".internal", ".home.arpa", ".ts.net"].contains { host.hasSuffix($0) }
    }

    switch (octets[0], octets[1]) {
    case (10, _), (192, 168), (169, 254): return true
    case (172, 16...31), (100, 64...127): return true
    default: return false
    }
  }
}

/// A model a `ModelServer` lists. Nil fields are ones the server did not report.
public struct ServerModel: Codable, Sendable, Hashable, Identifiable {
  public var id: String
  /// LM Studio's `loaded_context_length`.
  public var contextTokens: Int?
  /// LM Studio's `type == "vlm"`.
  public var images: Bool?

  /// Makes a model entry with whatever the server reported.
  public init(id: String, contextTokens: Int? = nil, images: Bool? = nil) {
    self.id = id
    self.contextTokens = contextTokens
    self.images = images
  }
}
