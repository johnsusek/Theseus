import ClaudeEngine
import Foundation

/// The server and model a conversation runs on, fixed at its first message.
public struct CustomModelRef: Codable, Sendable, Hashable {
  /// The id of the server entry in Settings.
  public var serverId: UUID
  /// The model's id on that server.
  public var modelId: String

  /// Makes a reference to `modelId` on the server `serverId`.
  public init(serverId: UUID, modelId: String) {
    self.serverId = serverId
    self.modelId = modelId
  }
}

/// The model servers custom-model conversations run on, which the launcher reads on every launch and resume.
@MainActor
public protocol CustomModelSource {
  /// Points a launch at `ref`'s server and model instead of Claude.
  func apply(_ ref: CustomModelRef, to options: inout SessionOptions) throws
  /// The custom model of a conversation started outside Theseus whose last reply came from `modelId`; nil when no server lists it.
  func match(modelId: String) throws -> CustomModelRef?
}

/// Points a launch at a `ModelServer` instead of Claude. Rebuilt from the current server entry on every launch and resume, so an
/// edited URL or key applies to existing conversations.
public enum CustomModelLaunch {
  /// Why a custom-model launch could not be set up.
  public enum Failure: Error, Sendable, Equatable {
    /// The conversation's server was deleted from Settings.
    case serverMissing(CustomModelRef)
    /// Neither the model nor its server has a context size, so the CLI would assume a Claude-size window.
    case contextMissing(server: String)
    /// A conversation started outside Theseus on this model, which more than one server's cached list has.
    case modelAmbiguous(String)
  }
}
