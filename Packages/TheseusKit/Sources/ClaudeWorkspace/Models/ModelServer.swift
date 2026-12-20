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
  public var baseURL: URL
  public var auth: Auth
  /// The context window of models whose own is unknown.
  public var contextTokens: Int?
  public var outputTokens: Int?
  /// Launches with the CLI's small tool set and none of this app's extras, for local models with small contexts.
  public var lean: Bool
  /// Whether models whose own type is unknown take images.
  public var images: Bool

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
}

/// A model a `ModelServer` lists. Nil fields are ones the server did not report.
public struct ServerModel: Codable, Sendable, Hashable, Identifiable {
  public var id: String
  /// LM Studio's `loaded_context_length`.
  public var contextTokens: Int?
  /// LM Studio's `type == "vlm"`.
  public var images: Bool?

  public init(id: String, contextTokens: Int? = nil, images: Bool? = nil) {
    self.id = id
    self.contextTokens = contextTokens
    self.images = images
  }
}

/// The server and model a conversation runs on, fixed at its first message.
public struct CustomModelRef: Codable, Sendable, Hashable {
  public var serverId: UUID
  public var modelId: String

  public init(serverId: UUID, modelId: String) {
    self.serverId = serverId
    self.modelId = modelId
  }
}
