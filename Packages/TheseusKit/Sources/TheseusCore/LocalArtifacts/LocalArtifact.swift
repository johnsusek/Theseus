import CryptoKit
import Darwin
import Foundation
import TheseusStorage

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

    private enum CodingKeys: String, CodingKey { case name, capabilities, symbol, tint }

    /// Refuses a name that could pass for other text where Theseus shows it: one over 64 Unicode scalars, so stacked combining marks
    /// count, or with a line break or a control or format character such as a direction override.
    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      name = try container.decode(String.self, forKey: .name)
      capabilities = try container.decodeIfPresent([String: Options].self, forKey: .capabilities)
      symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
      tint = try container.decodeIfPresent(String.self, forKey: .tint)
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

  public static func id(for folder: URL) -> String { folderId(canonicalFolder(folder).path) }

  /// 16 hex characters of the SHA-256 of `key`, which names an artifact's folder or a linked app's.
  static func folderId(_ key: String) -> String { String(hash(Data(key.utf8)).prefix(16)) }

  /// The folder's real path, with symlinks resolved and each name in the letter case the volume keeps, so every spelling of one folder
  /// is one artifact. It is standardized as the source list is, which writes /private/var as /var. A folder that does not exist keeps
  /// its standardized path.
  public static func canonicalFolder(_ folder: URL) -> URL {
    guard let resolved = realpath(folder.path, nil) else { return folder.standardizedFileURL }

    defer { free(resolved) }
    return URL(filePath: String(cString: resolved), directoryHint: .isDirectory).standardizedFileURL
  }

  public static func manifestFile(in folder: URL) -> URL { folder.appending(path: manifestFilename) }

  /// The SHA-256 of a file's bytes, which the registry keeps for a manifest the user approved and for each source the user vouched for.
  public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

  /// The hash of artifact.json and of each Swift file the build compiles, by path inside the folder.
  public static func sourceHashes(in folder: URL) throws -> [String: String] {
    let folder = canonicalFolder(folder)
    let root = folder.path + "/"
    var hashes = [manifestFilename: hash(try manifestData(in: folder))]

    for file in ExtensionSources.files(in: folder) where file.path.hasPrefix(root) {
      hashes[String(file.path.dropFirst(root.count))] = hash(try Data(contentsOf: file))
    }

    return hashes
  }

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

    let artifact = LocalArtifact(folder: folder, manifest: Manifest(name: manifestName(folder.lastPathComponent)))
    try StoreFile(manifestFile(in: folder)).write(artifact.manifest)
    return artifact
  }

  /// `name` without what a manifest's name may not hold: line breaks, control and format characters, and scalars past the 64th.
  public static func manifestName(_ name: String) -> String {
    let refused = CharacterSet.controlCharacters.union(.newlines)
    let scalars = name.unicodeScalars.filter { !refused.contains($0) }
    return String(scalars.prefix(nameLimit))
  }
}
