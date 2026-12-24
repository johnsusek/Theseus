import Foundation

/// An artifact's manifest read and decoded once: the hash of its bytes and what it declares. Making one throws when the manifest
/// does not read or decode. A manifest whose `grants.unknown` is not empty is never approved.
public struct ManifestCheck: Sendable {
  /// The hash of the manifest's bytes, as ``LocalArtifact/hash(_:)`` makes it.
  public let hash: String
  /// The decoded manifest.
  public let manifest: LocalArtifact.Manifest
  /// The capabilities and hosts the manifest declares.
  public let grants: AppletGrants

  /// Reads and checks the manifest in `folder`.
  public init(folder: URL) throws { try self.init(data: LocalArtifact.manifestData(in: folder)) }

  /// Checks manifest bytes already read.
  public init(data: Data) throws {
    hash = LocalArtifact.hash(data)
    manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: data)
    grants = manifest.grants
  }
}
