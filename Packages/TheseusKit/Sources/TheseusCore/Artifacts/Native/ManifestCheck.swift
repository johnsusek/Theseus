import Foundation

/// An artifact's manifest read and decoded once: its bytes, their hash and what it declares. Making one throws when artifact.json
/// does not read or decode. A manifest whose `grants.unknown` is not empty is never approved.
public struct ManifestCheck: Sendable {
  public let data: Data
  public let hash: String
  public let manifest: LocalArtifact.Manifest
  public let grants: AppGrants

  public init(folder: URL) throws { try self.init(data: LocalArtifact.manifestData(in: folder)) }

  /// Checks manifest bytes already read.
  public init(data: Data) throws {
    self.data = data
    hash = LocalArtifact.hash(data)
    manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: data)
    grants = manifest.grants
  }
}
