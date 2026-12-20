import Foundation

/// What Theseus knows of each native artifact folder that has loaded, by path: whether it is on, and what it last declared. It lives
/// outside projects, so a cloned repo cannot edit it.
public struct ExtensionRegistry: Codable, Equatable, Sendable {
  public struct Entry: Codable, Equatable, Sendable {
    public var enabled = true
    /// Set when the artifact crashed the runner, which also turns it off.
    public var crashed = false
    /// The sidebar lists the last build that loaded declared, so a window shows their segments before the artifact builds again.
    public var lists: [Mount] = []
    /// The hash of the manifest Theseus wrote or the user approved. Any other manifest opens on the approval page.
    public var manifestHash: String?
    /// Whether the app came from an external author. Nil means Theseus has yet to record its origin.
    public var shared: Bool?
    /// What the manifest of `manifestHash` declared, nil before any approval.
    public var approved: Approved?

    public init(enabled: Bool = true, crashed: Bool = false, lists: [Mount] = [], manifestHash: String? = nil, shared: Bool? = nil, approved: Approved? = nil) {
      self.enabled = enabled
      self.crashed = crashed
      self.lists = lists
      self.manifestHash = manifestHash
      self.shared = shared
      self.approved = approved
    }
  }

  /// The capabilities and fetch hosts of an approved manifest, so the page for a changed one can mark what it adds.
  public struct Approved: Codable, Equatable, Sendable {
    public var capabilities: Set<AppCapability>
    public var hosts: Set<String>

    public init(_ grants: AppGrants) {
      capabilities = grants.capabilities
      hosts = Set(grants.hosts)
    }

    /// The capabilities of `grants` this approval did not cover: one it lacks, or `fetch` with a host it lacks.
    public func added(in grants: AppGrants) -> Set<AppCapability> {
      var added = grants.capabilities.subtracting(capabilities)

      if grants.capabilities.contains(.fetch), !Set(grants.hosts).isSubset(of: hosts) {
        added.insert(.fetch)
      }

      return added
    }
  }

  /// A Viewer tab or sidebar list as a build declared it.
  public struct Mount: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var systemImage: String

    public init(id: String, title: String, systemImage: String) {
      self.id = id
      self.title = title
      self.systemImage = systemImage
    }
  }

  public var artifacts: [String: Entry] = [:]

  public init(artifacts: [String: Entry] = [:]) { self.artifacts = artifacts }

  public mutating func recordApproval(of folder: URL, manifestHash: String, grants: AppGrants, userConfirmed: Bool) {
    let path = folder.standardizedFileURL.path
    artifacts[path, default: Entry()].manifestHash = manifestHash
    artifacts[path]?.approved = Approved(grants)

    if artifacts[path]?.shared == nil {
      artifacts[path]?.shared = userConfirmed
    }
  }

  public func isShared(_ folder: URL, library: URL = LocalArtifacts.library) -> Bool {
    if artifacts[folder.standardizedFileURL.path]?.shared == true { return true }

    do {
      return try AppSource.read(appFolder: folder, library: library) != nil
    } catch {
      log.error("Artifact provenance in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return true
    }
  }

  /// Whether the artifact in `folder` may run, given the bytes of its manifest now, nil when it does not read.
  public func approval(of folder: URL, manifest: Data?, library: URL = LocalArtifacts.library) -> ExtensionApproval {
    guard let manifest, let entry = artifacts[folder.standardizedFileURL.path], entry.manifestHash == LocalArtifact.hash(manifest) else { return .unapproved }

    do {
      let grants = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest).grants
      guard grants.unknown.isEmpty else { return .unapproved }

      if grants.allows(.conversations), try AppSource.read(appFolder: folder, library: library) != nil { return .unapproved }
    } catch {
      return .unapproved
    }

    if entry.crashed { return .crashed }

    return entry.enabled ? .on : .off
  }
}

/// Whether a native artifact may build and load. An unapproved one shows the approval page and builds nothing.
public enum ExtensionApproval: Equatable, Sendable {
  case unapproved, off, crashed, on
}

/// The registry's file in the library folder.
public struct ExtensionStore: Sendable {
  public let folder: URL

  public init(folder: URL) { self.folder = folder }

  public var registryFile: URL { folder.appending(path: "registry.json") }

  public func readRegistry() throws -> ExtensionRegistry { try decode(registryFile) ?? ExtensionRegistry() }

  public func writeRegistry(_ registry: ExtensionRegistry) throws { try write(registry, to: registryFile) }

  private func decode<Value: Decodable>(_ url: URL) throws -> Value? {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    do {
      return try decoder.decode(Value.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  private func write(_ value: some Encodable, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: url, options: .atomic)
  }
}
