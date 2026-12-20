import Foundation

/// An artifact's manifest read and decoded once: its bytes, their hash and what it declares. Making one throws when artifact.json
/// does not read or decode. The app's source.json is read only when asked for, or when the manifest asks for conversations, which
/// a linked app is never granted.
public struct ManifestCheck: Sendable {
  /// What keeps a manifest that reads from being approved.
  public enum Refusal: Equatable, Sendable {
    /// An app from a link asks for conversations.
    case linkedConversations
    /// Capabilities this Theseus does not know, or `fetch` hosts that are not host names.
    case unknown([String])
  }

  public let data: Data
  public let hash: String
  public let manifest: LocalArtifact.Manifest
  public let grants: AppGrants
  private let folder: URL
  private let library: URL

  public init(folder: URL, library: URL = LocalArtifacts.library) throws {
    try self.init(data: LocalArtifact.manifestData(in: folder), folder: folder, library: library)
  }

  /// Checks manifest bytes already read from `folder`.
  public init(data: Data, folder: URL, library: URL = LocalArtifacts.library) throws {
    self.data = data
    self.folder = folder
    self.library = library
    hash = LocalArtifact.hash(data)
    manifest = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: data)
    grants = manifest.grants
  }

  /// The link the app came from, read from its source.json now; nil for an artifact made here.
  public func source() throws -> AppSource? { try AppSource.read(appFolder: folder, library: library) }

  /// What keeps the manifest from approval, nil when nothing does. Throws when the manifest asks for conversations and source.json
  /// does not read.
  public func refusal() throws -> Refusal? { refusal(source: grants.allows(.conversations) ? try source() : nil) }

  /// The same, with the source the caller already read.
  public func refusal(source: AppSource?) -> Refusal? {
    if source != nil, grants.allows(.conversations) { return .linkedConversations }

    return grants.unknown.isEmpty ? nil : .unknown(grants.unknown)
  }
}
