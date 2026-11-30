import Foundation

struct ToolFailure: LocalizedError {
  let errorDescription: String?

  init(_ message: String) { errorDescription = message }
}
