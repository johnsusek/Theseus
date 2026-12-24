import Foundation

/// An error that carries only a message, which a tool call reports back as its result.
public struct ToolFailure: LocalizedError {
  /// The message.
  public let errorDescription: String?

  /// Makes a failure with `message`.
  public init(_ message: String) { errorDescription = message }
}
