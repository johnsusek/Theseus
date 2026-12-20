import Foundation
import TheseusStorage

/// What Theseus knows of each native artifact folder that has loaded, by its real path: whether it is on, what it last declared, and
/// whether the user lets Claude read and drive it. It lives outside projects, so a cloned repo cannot edit it.
public struct ExtensionRegistry: Codable, Equatable, Sendable {
  public struct Entry: Codable, Equatable, Sendable {
    public var enabled = true
    /// Set when the artifact crashed the runner, which also turns it off.
    public var crashed = false
    /// The sidebar lists the last build that loaded declared, so a window shows their segments before the artifact builds again.
    public var lists: [Mount] = []
    /// The hash of the manifest the user approved. Any other manifest opens on the approval page.
    public var manifestHash: String?
    /// What the manifest of `manifestHash` declared, nil before any approval.
    public var approved: Approved?
    /// The sources the user vouched for, letting Claude read and drive the artifact while they still match: the hash of artifact.json
    /// and of each compiled Swift file, by path inside the folder. Nil when the user did not vouch for it.
    public var vouch: [String: String]?
    /// What the person granted an app that runs in its own process. Such an app runs whatever its manifest says, with the part of
    /// these grants the manifest still declares; nil for every other artifact.
    public var granted: [String: LocalArtifact.Manifest.Options]?

    public init(enabled: Bool = true, crashed: Bool = false, lists: [Mount] = [], manifestHash: String? = nil, approved: Approved? = nil, vouch: [String: String]? = nil, granted: [String: LocalArtifact.Manifest.Options]? = nil) {
      self.enabled = enabled
      self.crashed = crashed
      self.lists = lists
      self.manifestHash = manifestHash
      self.approved = approved
      self.vouch = vouch
      self.granted = granted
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

  /// The key of a folder's entry: its real path, so another spelling of the same folder finds the same entry.
  public static func key(for folder: URL) -> String { LocalArtifact.canonicalFolder(folder).path }

  /// Records the user's approval of a manifest. `vouch` holds the sources the user vouched for, nil when the user did not.
  public mutating func recordApproval(of folder: URL, manifestHash: String, grants: AppGrants, vouch: [String: String]?) {
    let key = Self.key(for: folder)
    artifacts[key, default: Entry()].manifestHash = manifestHash
    artifacts[key]?.approved = Approved(grants)
    artifacts[key]?.vouch = vouch
  }

  /// Whether Claude may read and drive the artifact: the user vouched for it and every source still matches. An app from a link never
  /// counts, and neither does a folder whose sources do not read.
  public func isVouched(_ folder: URL, library: URL = LocalArtifacts.library) -> Bool {
    let folder = LocalArtifact.canonicalFolder(folder)
    guard let vouch = artifacts[folder.path]?.vouch else { return false }

    do {
      guard try AppSource.read(appFolder: folder, library: library) == nil else { return false }

      return try LocalArtifact.sourceHashes(in: folder) == vouch
    } catch {
      log.error("Sources of \(folder.path, privacy: .public) not checked: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  /// Whether the user vouched for the artifact and a source changed since outside Claude, so only the user can vouch for it again.
  public func vouchIsStale(_ folder: URL, library: URL = LocalArtifacts.library) -> Bool {
    artifacts[Self.key(for: folder)]?.vouch != nil && !isVouched(folder, library: library)
  }

  /// Keeps each vouch current after a Theseus session wrote `file`: when it is a source of an artifact the user vouched for, its hash
  /// joins the vouch. Returns the folders whose vouch changed.
  @discardableResult
  public mutating func vouchForWrite(of file: URL) -> [String] {
    let path = LocalArtifact.canonicalFolder(file).path
    var changed: [String] = []

    for (key, entry) in artifacts where entry.vouch != nil && path.hasPrefix(key + "/") {
      let source = String(path.dropFirst(key.count + 1))

      do {
        guard let hash = try LocalArtifact.sourceHashes(in: URL(filePath: key, directoryHint: .isDirectory))[source], entry.vouch?[source] != hash else { continue }

        artifacts[key]?.vouch?[source] = hash
        changed.append(key)
      } catch {
        log.error("Sources of \(key, privacy: .public) not hashed: \(error.localizedDescription, privacy: .public)")
      }
    }

    return changed
  }

  /// Whether the artifact in `folder` may run, given the bytes of its manifest now, nil when it does not read.
  public func approval(of folder: URL, manifest: Data?, library: URL = LocalArtifacts.library) -> ExtensionApproval {
    // An app keeps running through any change to its manifest; what the change asks for waits in `pendingGrants`.
    if let manifest, let entry = artifacts[Self.key(for: folder)], entry.granted != nil {
      do {
        _ = try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest)
      } catch {
        return .unapproved
      }

      if entry.crashed { return .crashed }

      return entry.enabled ? .on : .off
    }

    guard let manifest, let entry = artifacts[Self.key(for: folder)], entry.manifestHash == LocalArtifact.hash(manifest) else { return .unapproved }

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
    guard let granted = artifacts[Self.key(for: folder)]?.granted else { return nil }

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
    guard let granted = artifacts[Self.key(for: folder)]?.granted else { return [:] }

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

  public func readRegistry() throws -> ExtensionRegistry { try StoreFile(registryFile).read() ?? ExtensionRegistry() }

  public func writeRegistry(_ registry: ExtensionRegistry) throws { try StoreFile(registryFile).write(registry) }
}
