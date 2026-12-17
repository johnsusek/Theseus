import Foundation

/// The CLI sidecar beside an agent's JSONL transcript.
struct SubagentMetadata: Decodable, Sendable {
  let agentType: String?
  let description: String?
  let toolUseId: String?
  let spawnDepth: Int?
  let finished: Bool?

  static func sidecar(for transcript: URL) -> URL { transcript.deletingPathExtension().appendingPathExtension("meta.json") }

  static func read(for transcript: URL) -> SubagentMetadata? {
    let file = sidecar(for: transcript)

    do {
      return try load(from: file)
    } catch {
      log.error("Subagent meta \(file.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  static func load(from file: URL) throws -> SubagentMetadata? {
    do {
      return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }
}
