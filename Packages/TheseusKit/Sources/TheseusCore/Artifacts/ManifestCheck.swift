import Foundation

/// An artifact's manifest read and decoded once: the hash of its bytes and what it declares. Making one throws when the manifest
/// does not read or decode. A manifest whose `grants.unknown` is not empty is never approved.
public struct ManifestCheck: Sendable {
  public let hash: String
  public let manifest: LocalArtifact.Manifest
  public let grants: AppletGrants

  public init(folder: URL) throws { try self.init(data: LocalArtifact.manifestData(in: folder)) }

  /// Checks manifest bytes already read.
  public init(data: Data) throws {
    hash = LocalArtifact.hash(data)
    manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: data)
    grants = manifest.grants
  }
}
