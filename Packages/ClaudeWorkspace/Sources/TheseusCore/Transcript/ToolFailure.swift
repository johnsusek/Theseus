import Foundation

public struct ToolFailure: LocalizedError {
  public let errorDescription: String?

  public init(_ message: String) { errorDescription = message }
}
