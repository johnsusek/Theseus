import ClaudeWorkspace
import Foundation

/// A custom-model conversation that cannot launch says why in its send's alert.
extension CustomModelLaunch.Failure: @retroactive LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .serverMissing(let ref): String(localized: .conversationCustomServerMissing(model: ref.modelId))
    case .contextMissing(let server): String(localized: .conversationCustomContextMissing(server: server))
    case .modelUnmatched(let model): String(localized: .conversationCustomModelUnmatched(model: model))
    case .modelAmbiguous(let model): String(localized: .conversationCustomModelAmbiguous(model: model))
    }
  }
}
