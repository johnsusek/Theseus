import CryptoKit
import Foundation

/// A folder on disk shown in the app at `artifact://<id>/`. Its `artifact.json` names it.
public struct LocalArtifact: Equatable, Sendable {
  public struct Manifest: Codable, Equatable, Sendable {
    /// A capability's settings, such as `fetch`'s hosts, which later capabilities read.
    public struct Options: Codable, Equatable, Sendable {
      /// For `fetch`, the hosts the app may reach; a leading `*.` matches subdomains.
      public var hosts: [String]?

      public init(hosts: [String]? = nil) { self.hosts = hosts }
    }

    public var name: String
    public var capabilities: [String: Options]?
    /// An SF Symbol name for an app's icon, drawn in white on a tile in `tint`.
    public var symbol: String?
    /// One of `AppTint`'s names.
    public var tint: String?

    public init(name: String, capabilities: [String: Options]? = nil, symbol: String? = nil, tint: String? = nil) {
      self.name = name
      self.capabilities = capabilities
      self.symbol = symbol
      self.tint = tint
    }

    /// Whether the manifest asks for an icon of its own rather than the template's.
    public var hasIcon: Bool { symbol != nil || tint != nil }

    public var grants: AppGrants { AppGrants(declared: capabilities ?? [:]) }
  }

  public static let scheme = "artifact"
  static let manifestFilename = "artifact.json"

  public var folder: URL
  public var manifest: Manifest
  /// Whether the folder holds Swift files and no `index.html`, so it runs as a compiled SwiftUI view rather than a web page.
  public var isNative: Bool

  public init(folder: URL, manifest: Manifest) {
    self.folder = folder
    self.manifest = manifest
    isNative = Self.isNative(folder)
  }

  public static func isNative(_ folder: URL) -> Bool {
    !FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path) && !ExtensionSources.files(in: folder).isEmpty
  }

  /// A hash of the folder's path, so each artifact is its own origin and keeps its address across launches.
  public var id: String { Self.id(for: folder) }
  /// A web artifact's `artifact://` page, or a native artifact's first tab.
  public var url: URL { isNative ? MountAddress(artifact: id).url : URL(string: "\(Self.scheme)://\(id)/")! }

  public static func id(for folder: URL) -> String { SHA256.hash(data: Data(folder.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }

  public static func manifestFile(in folder: URL) -> URL { folder.appending(path: manifestFilename) }

  /// The SHA-256 of a manifest's bytes, which the registry keeps for a manifest Theseus wrote or the user approved.
  public static func hash(_ manifest: Data) -> String { SHA256.hash(data: manifest).map { String(format: "%02x", $0) }.joined() }

  public static func read(_ folder: URL) throws -> LocalArtifact {
    let data = try Data(contentsOf: manifestFile(in: folder))
    return LocalArtifact(folder: folder, manifest: try JSONDecoder().decode(Manifest.self, from: data))
  }

  /// Reads the folder's manifest, or writes one named after the folder.
  public static func adopt(_ folder: URL) throws -> LocalArtifact {
    guard FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path) || isNative(folder) else { throw ToolFailure("\(folder.path) has no index.html and no Swift files.") }

    if FileManager.default.fileExists(atPath: manifestFile(in: folder).path) { return try read(folder) }

    let artifact = LocalArtifact(folder: folder, manifest: Manifest(name: folder.lastPathComponent))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(artifact.manifest).write(to: manifestFile(in: folder), options: .atomic)
    return artifact
  }
}
