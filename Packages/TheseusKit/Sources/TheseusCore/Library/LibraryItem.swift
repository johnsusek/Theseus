import CryptoKit
import Darwin
import Foundation
import TheseusStorage

extension Library {
  /// A folder on disk that Theseus shows: a web artifact at `artifact://<id>/`, named by its `artifact.json`, or an applet, named by its
  /// `applet.json`.
  public struct Item: Equatable, Sendable {
    /// What `artifact.json` or `applet.json` declares: a name, capabilities and an applet's icon.
    public struct Manifest: Codable, Equatable, Sendable {
      /// A capability's settings, empty for every capability so far: each is declared as `{}`.
      public struct Options: Codable, Equatable, Sendable {
        public init() {}
      }

      /// The name Theseus shows for the artifact.
      public var name: String
      /// Each declared capability's settings, by capability name; nil when the manifest declares none.
      public var capabilities: [String: Options]?
      /// An applet's icon: a symbol on a tile.
      public var icon: Icon?

      /// Makes a manifest without checking `name`; decoding is where a bad name is refused.
      public init(name: String, capabilities: [String: Options]? = nil, icon: Icon? = nil) {
        self.name = name
        self.capabilities = capabilities
        self.icon = icon
      }

      private enum CodingKeys: String, CodingKey { case name, capabilities, icon }

      /// Refuses a name that could pass for other text where Theseus shows it: one over 64 Unicode scalars, so stacked combining marks
      /// count, or with a line break or a control or format character such as a direction override.
      public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        capabilities = try container.decodeIfPresent([String: Options].self, forKey: .capabilities)
        icon = try container.decodeIfPresent(Icon.self, forKey: .icon)
        guard name.unicodeScalars.count <= Library.Item.nameLimit else { throw ToolFailure("The manifest's name is longer than \(Library.Item.nameLimit) characters.") }

        if let scalar = name.unicodeScalars.first(where: CharacterSet.newlines.contains) {
          throw ToolFailure("The manifest's name holds a line break (U+\(String(format: "%04X", scalar.value))).")
        }

        if let scalar = name.unicodeScalars.first(where: CharacterSet.controlCharacters.contains) {
          throw ToolFailure("The manifest's name holds a control or format character (U+\(String(format: "%04X", scalar.value))).")
        }
      }

      /// The declared capabilities sorted into known capabilities and unknown names.
      public var grants: AppletGrants { AppletGrants(declared: capabilities ?? [:]) }
    }

    static let nameLimit = 64
    /// The largest manifest Theseus reads.
    static let manifestLimit = 64 << 10
    /// The URL scheme web artifacts are served under.
    public static let scheme = "artifact"
    /// A web artifact's manifest.
    public static let artifactManifest = "artifact.json"
    /// An applet's manifest, which makes its folder an applet.
    public static let appletManifest = "applet.json"

    /// The library item's folder.
    public var folder: URL
    /// The folder's decoded manifest.
    public var manifest: Manifest
    /// Whether the folder holds `applet.json`, so it runs as compiled SwiftUI views rather than a web page.
    public var isApplet: Bool

    /// Makes a library item for `folder`, checking the disk for `applet.json` to set ``isApplet``.
    public init(folder: URL, manifest: Manifest) {
      self.folder = folder
      self.manifest = manifest
      isApplet = Self.isApplet(folder)
    }

    /// Whether `folder` holds an `applet.json`.
    public static func isApplet(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: appletManifest).path) }

    /// A hash of the folder's path, so each library item is its own origin and keeps its address across launches.
    public var id: String { Self.id(for: folder) }
    /// A web artifact's `artifact://` page, or an applet's first tab.
    public var url: URL { isApplet ? MountAddress(applet: id).url : URL(string: "\(Self.scheme)://\(id)/")! }

    /// The id of the library item in `folder`, from the folder's real path.
    public static func id(for folder: URL) -> String { folderId(canonicalFolder(folder).path) }

    /// 16 hex characters of the SHA-256 of `key`, which names a library item's folder by its real path or a linked applet by its address.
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

    static func manifestFilename(in folder: URL) -> String { isApplet(folder) ? appletManifest : artifactManifest }

    /// The SHA-256 of a file's bytes, which the registry keeps for a manifest the user approved and for each source the user vouched for.
    public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// The hash of the manifest and of each Swift file the build compiles, by path inside the folder.
    public static func sourceHashes(in folder: URL) throws -> [String: String] {
      let folder = canonicalFolder(folder)
      if isApplet(folder) { return try AppletSnapshot(in: folder).hashes }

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
      let descriptor = Darwin.open(folder.appending(path: name).path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | (name == appletManifest ? O_NOFOLLOW : 0))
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
    public static func read(_ folder: URL) throws -> Library.Item {
      Library.Item(folder: folder, manifest: try JSONDecoder().decode(Manifest.self, from: try manifestData(in: folder)))
    }

    public static let appletLocation = String(localized: .appletFolderRequired)

    public static func isAppletFolder(_ folder: URL, in project: URL) -> Bool {
      let resolved = canonicalFolder(folder)
      let expected = canonicalFolder(project).appending(path: "applets", directoryHint: .isDirectory)
      return resolved.deletingLastPathComponent().path == expected.path && !resolved.lastPathComponent.hasPrefix(".")
    }

    /// Reads the folder's manifest, or writes one named after the folder, leaving out what a manifest's name may not hold: `applet.json`
    /// for an applet, `artifact.json` for a web artifact, which needs an `index.html`.
    public static func adopt(_ folder: URL, applet: Bool) throws -> Library.Item {
      let file = folder.appending(path: applet ? appletManifest : artifactManifest)

      if FileManager.default.fileExists(atPath: file.path) { return try read(folder) }

      guard applet || FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path) else { throw ToolFailure("\(folder.path) has no index.html.") }

      let manifest = Manifest(name: manifestName(folder.lastPathComponent))
      try StoreFile(file).write(manifest)
      return Library.Item(folder: folder, manifest: manifest)
    }

    /// `name` without what a manifest's name may not hold: line breaks, control and format characters, and scalars past the 64th.
    public static func manifestName(_ name: String) -> String {
      let refused = CharacterSet.controlCharacters.union(.newlines)
      let scalars = name.unicodeScalars.filter { !refused.contains($0) }
      return String(scalars.prefix(nameLimit))
    }
  }
}
