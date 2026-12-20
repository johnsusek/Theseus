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
    /// What the person granted an app that runs in its own process. Such an app runs whatever its manifest says, with the part of
    /// these grants the manifest still declares; nil for every other artifact.
    public var granted: [String: LocalArtifact.Manifest.Options]?

    public init(enabled: Bool = true, crashed: Bool = false, lists: [Mount] = [], manifestHash: String? = nil, shared: Bool? = nil, granted: [String: LocalArtifact.Manifest.Options]? = nil) {
      self.enabled = enabled
      self.crashed = crashed
      self.lists = lists
      self.manifestHash = manifestHash
      self.shared = shared
      self.granted = granted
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

  public mutating func recordApproval(of folder: URL, manifestHash: String, userConfirmed: Bool) {
    let path = folder.standardizedFileURL.path
    artifacts[path, default: Entry()].manifestHash = manifestHash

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
    // An app keeps running through any change to its manifest; what the change asks for waits in `pendingGrants`.
    if let manifest, let entry = artifacts[folder.standardizedFileURL.path], entry.granted != nil {
      do {
        _ = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest)
      } catch {
        return .unapproved
      }

      if entry.crashed { return .crashed }

      return entry.enabled ? .on : .off
    }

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

  /// What an app may use now: each granted capability its manifest still declares, and for `fetch` the declared hosts that were
  /// granted. Nil for an artifact that is not such an app.
  public func appGrants(of folder: URL, manifest: LocalArtifact.Manifest) -> AppGrants? {
    guard let granted = artifacts[folder.standardizedFileURL.path]?.granted else { return nil }

    var kept: [String: LocalArtifact.Manifest.Options] = [:]

    for (name, options) in manifest.capabilities ?? [:] {
      guard let grant = granted[name] else { continue }

      kept[name] = name == AppCapability.fetch.rawValue ? .init(hosts: (options.hosts ?? []).filter { (grant.hosts ?? []).contains($0) }) : options
    }

    return AppGrants(declared: kept)
  }

  /// What an app's manifest declares beyond its grants, which waits for the person's click: a capability not granted, or `fetch`
  /// hosts not granted. Empty for an artifact that is not such an app.
  public func pendingGrants(of folder: URL, manifest: LocalArtifact.Manifest) -> [String: LocalArtifact.Manifest.Options] {
    guard let granted = artifacts[folder.standardizedFileURL.path]?.granted else { return [:] }

    var pending: [String: LocalArtifact.Manifest.Options] = [:]

    for (name, options) in manifest.capabilities ?? [:] {
      guard let grant = granted[name] else {
        pending[name] = options
        continue
      }

      let hosts = (options.hosts ?? []).filter { !(grant.hosts ?? []).contains($0) }

      if name == AppCapability.fetch.rawValue, !hosts.isEmpty { pending[name] = .init(hosts: hosts) }
    }

    return pending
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
