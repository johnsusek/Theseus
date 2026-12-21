import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// Model servers held in memory: the servers that exist, and what matching a model id answers.
struct ModelServers: CustomModelSource {
  var servers: Set<UUID> = []
  var matches: [String: Result<CustomModelRef, CustomModelLaunch.Failure>] = [:]

  func apply(_ ref: CustomModelRef, to options: inout SessionOptions) throws {
    guard servers.contains(ref.serverId) else { throw CustomModelLaunch.Failure.serverMissing(ref) }

    options.model = ref.modelId
  }

  func match(modelId: String) throws -> CustomModelRef? { try matches[modelId]?.get() }
}
