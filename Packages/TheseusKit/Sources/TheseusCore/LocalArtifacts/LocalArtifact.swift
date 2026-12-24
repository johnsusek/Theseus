import CryptoKit
import Darwin
import Foundation
import TheseusStorage

/// A folder on disk that Theseus shows: a web artifact at `artifact://<id>/`, named by its `artifact.json`, or an applet, named by its
/// `applet.json`.
public struct LocalArtifact: Equatable, Sendable {
  /// What `artifact.json` or `applet.json` declares: a name, capabilities and a Dock icon.
  public struct Manifest: Codable, Equatable, Sendable {
    /// A capability's settings, such as `fetch`'s hosts, which later capabilities read.
    public struct Options: Codable, Equatable, Sendable {
      /// For `fetch`, the hosts the applet may reach; a leading `*.` matches subdomains.
      public var hosts: [String]?

      /// Makes options with the given `fetch` hosts.
      public init(hosts: [String]? = nil) { self.hosts = hosts }
    }

    /// The name Theseus shows for the artifact.
    public var name: String
    /// Each declared capability's settings, by capability name; nil when the manifest declares none.
    public var capabilities: [String: Options]?
    /// An SF Symbol name for a Dock applet's icon, drawn in white on a tile in `tint`.
    public var symbol: String?
    /// One of `AppletTint`'s names.
    public var tint: String?

    /// Makes a manifest without checking `name`; decoding is where a bad name is refused.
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
      guard name.unicodeScalars.count <= LocalArtifact.nameLimit else { throw ToolFailure("The manifest's name is longer than \(LocalArtifact.nameLimit) characters.") }

      if let scalar = name.unicodeScalars.first(where: CharacterSet.newlines.contains) {
        throw ToolFailure("The manifest's name holds a line break (U+\(String(format: "%04X", scalar.value))).")
      }

      if let scalar = name.unicodeScalars.first(where: CharacterSet.controlCharacters.contains) {
        throw ToolFailure("The manifest's name holds a control or format character (U+\(String(format: "%04X", scalar.value))).")
      }
    }

    /// The declared capabilities sorted into known capabilities, `fetch` hosts and unknown names.
    public var grants: AppletGrants { AppletGrants(declared: capabilities ?? [:]) }
  }

  static let nameLimit = 64
  /// The largest manifest Theseus reads.
  static let manifestLimit = 64 << 10
  /// The URL scheme web artifacts are served under.
  public static let scheme = "artifact"
  /// A web artifact's manifest.
  public static let pageManifest = "artifact.json"
  /// An applet's manifest, which makes its folder an applet.
  public static let appletManifest = "applet.json"

  /// The artifact's folder.
  public var folder: URL
  /// The folder's decoded manifest.
  public var manifest: Manifest
  /// Whether the folder holds `applet.json`, so it runs as compiled SwiftUI views rather than a web page.
  public var isApplet: Bool

  /// Makes an artifact for `folder`, checking the disk for `applet.json` to set ``isApplet``.
  public init(folder: URL, manifest: Manifest) {
    self.folder = folder
    self.manifest = manifest
    isApplet = Self.isApplet(folder)
  }

  /// Whether `folder` holds an `applet.json`.
  public static func isApplet(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: appletManifest).path) }

  /// A hash of the folder's path, so each artifact is its own origin and keeps its address across launches.
  public var id: String { Self.id(for: folder) }
  /// A web artifact's `artifact://` page, or an applet's first tab.
  public var url: URL { isApplet ? MountAddress(applet: id).url : URL(string: "\(Self.scheme)://\(id)/")! }

  /// The id of the artifact in `folder`, from the folder's real path.
  public static func id(for folder: URL) -> String { folderId(canonicalFolder(folder).path) }

  /// 16 hex characters of the SHA-256 of `key`, which names an artifact's folder by its real path or a linked applet by its address.
  static func folderId(_ key: String) -> String { String(hash(Data(key.utf8)).prefix(16)) }

  /// The folder's real path, with symlinks resolved and each name in the letter case the volume keeps, so every spelling of one folder
  /// is one artifact. It is standardized as the source list is, which writes /private/var as /var. A folder that does not exist keeps
  /// its standardized path.
  public static func canonicalFolder(_ folder: URL) -> URL {
    guard let resolved = realpath(folder.path, nil) else { return folder.standardizedFileURL }

    defer { free(resolved) }
    return URL(filePath: String(cString: resolved), directoryHint: .isDirectory).standardizedFileURL
  }

  /// The folder's manifest: `applet.json` in an applet, `artifact.json` in any other folder.
  public static func manifestFile(in folder: URL) -> URL { folder.appending(path: manifestFilename(in: folder)) }

  static func manifestFilename(in folder: URL) -> String { isApplet(folder) ? appletManifest : pageManifest }

  /// The SHA-256 of a file's bytes, which the registry keeps for a manifest the user approved and for each source the user vouched for.
  public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

  /// The hash of the manifest and of each Swift file the build compiles, by path inside the folder.
  public static func sourceHashes(in folder: URL) throws -> [String: String] {
    let folder = canonicalFolder(folder)
    let root = folder.path + "/"
    var hashes = [manifestFilename(in: folder): hash(try manifestData(in: folder))]

    for file in AppletSources.files(in: folder) where file.path.hasPrefix(root) {
      hashes[String(file.path.dropFirst(root.count))] = hash(try Data(contentsOf: file))
    }

    return hashes
  }

  /// The bytes of the folder's manifest, refused by its size before any read when it passes 64 KB.
  public static func manifestData(in folder: URL) throws -> Data {
    let name = manifestFilename(in: folder)
    let descriptor = open(folder.appending(path: name).path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw ArtifactRoutes.fileAccessError(errno) }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ToolFailure("\(name) is not a regular file.") }
    guard info.st_size <= manifestLimit else { throw ToolFailure("\(name) is larger than 64 KB.") }

    // The file can grow between the size check and the read.
    let data = try handle.read(upToCount: manifestLimit + 1) ?? Data()
    guard data.count <= manifestLimit else { throw ToolFailure("\(name) is larger than 64 KB.") }

    return data
  }

  /// Reads and decodes the folder's manifest; throws when it is missing, too large or invalid.
  public static func read(_ folder: URL) throws -> LocalArtifact {
    LocalArtifact(folder: folder, manifest: try JSONDecoder().decode(Manifest.self, from: try manifestData(in: folder)))
  }

  /// Reads the folder's manifest, or writes one named after the folder, leaving out what a manifest's name may not hold: `applet.json`
  /// for an applet, `artifact.json` for a web artifact, which needs an `index.html`.
  public static func adopt(_ folder: URL, applet: Bool) throws -> LocalArtifact {
    let file = folder.appending(path: applet ? appletManifest : pageManifest)

    if FileManager.default.fileExists(atPath: file.path) { return try read(folder) }

    guard applet || FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path) else { throw ToolFailure("\(folder.path) has no index.html.") }

    let manifest = Manifest(name: manifestName(folder.lastPathComponent))
    try StoreFile(file).write(manifest)
    return LocalArtifact(folder: folder, manifest: manifest)
  }

  /// `name` without what a manifest's name may not hold: line breaks, control and format characters, and scalars past the 64th.
  public static func manifestName(_ name: String) -> String {
    let refused = CharacterSet.controlCharacters.union(.newlines)
    let scalars = name.unicodeScalars.filter { !refused.contains($0) }
    return String(scalars.prefix(nameLimit))
  }
}
