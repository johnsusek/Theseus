import CryptoKit
import Darwin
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

    public init(name: String, capabilities: [String: Options]? = nil) {
      self.name = name
      self.capabilities = capabilities
    }

    private enum CodingKeys: String, CodingKey { case name, capabilities }

    /// Refuses a name that could pass for other text where Theseus shows it: one over 64 Unicode scalars, so stacked combining marks
    /// count, or with a line break or a control or format character such as a direction override.
    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      name = try container.decode(String.self, forKey: .name)
      capabilities = try container.decodeIfPresent([String: Options].self, forKey: .capabilities)
      guard name.unicodeScalars.count <= LocalArtifact.nameLimit else { throw ToolFailure("The name in artifact.json is longer than \(LocalArtifact.nameLimit) characters.") }

      if let scalar = name.unicodeScalars.first(where: CharacterSet.newlines.contains) {
        throw ToolFailure("The name in artifact.json holds a line break (U+\(String(format: "%04X", scalar.value))).")
      }

      if let scalar = name.unicodeScalars.first(where: CharacterSet.controlCharacters.contains) {
        throw ToolFailure("The name in artifact.json holds a control or format character (U+\(String(format: "%04X", scalar.value))).")
      }
    }

    public var grants: AppGrants { AppGrants(declared: capabilities ?? [:]) }
  }

  static let nameLimit = 64
  /// The largest artifact.json Theseus reads.
  static let manifestLimit = 64 << 10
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

  /// The bytes of the folder's artifact.json, refused by its size before any read when it passes 64 KB.
  public static func manifestData(in folder: URL) throws -> Data {
    let descriptor = open(manifestFile(in: folder).path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw ArtifactRoutes.fileAccessError(errno) }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ToolFailure("\(manifestFilename) is not a regular file.") }
    guard info.st_size <= manifestLimit else { throw ToolFailure("\(manifestFilename) is larger than 64 KB.") }

    // The file can grow between the size check and the read.
    let data = try handle.read(upToCount: manifestLimit + 1) ?? Data()
    guard data.count <= manifestLimit else { throw ToolFailure("\(manifestFilename) is larger than 64 KB.") }

    return data
  }

  public static func read(_ folder: URL) throws -> LocalArtifact {
    LocalArtifact(folder: folder, manifest: try JSONDecoder().decode(Manifest.self, from: try manifestData(in: folder)))
  }

  /// Reads the folder's manifest, or writes one named after the folder, leaving out what a manifest's name may not hold.
  public static func adopt(_ folder: URL) throws -> LocalArtifact {
    guard FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path) || isNative(folder) else { throw ToolFailure("\(folder.path) has no index.html and no Swift files.") }

    if FileManager.default.fileExists(atPath: manifestFile(in: folder).path) { return try read(folder) }

    let refused = CharacterSet.controlCharacters.union(.newlines)
    let scalars = folder.lastPathComponent.unicodeScalars.filter { !refused.contains($0) }
    let artifact = LocalArtifact(folder: folder, manifest: Manifest(name: String(scalars.prefix(nameLimit))))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(artifact.manifest).write(to: manifestFile(in: folder), options: .atomic)
    return artifact
  }
}
