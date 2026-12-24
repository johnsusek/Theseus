import Foundation
import TheseusStorage

/// What the user decided about each artifact folder, by its real path: whether it may run and with what grants, whether it is on,
/// what it last declared, whether the user lets Claude read and drive it, and how many questions it asked today. It lives in one
/// file outside projects, so a cloned repo cannot edit it.
public struct ArtifactRegistry: Codable, Equatable, Sendable {
  /// What Theseus serves from an artifact folder: a web page through `artifact://`, or an applet's builds, data and answers.
  public enum Kind: Sendable {
    case page, applet
  }

  /// What became of one `ask` call: counted against the day's allowance, refused because the day's allowance is spent, or refused
  /// because the artifact has no entry.
  public enum AskOutcome: Equatable, Sendable {
    case counted, spent, unrecorded
  }

  /// The questions an applet asked on one day.
  public struct Asked: Codable, Equatable, Sendable {
    /// The day as `yyyy-MM-dd`.
    public var day: String
    /// How many `ask` calls the applet made that day.
    public var count: Int
  }

  /// What the registry holds for one artifact folder.
  public struct Entry: Codable, Equatable, Sendable {
    /// Whether the user turned the artifact on.
    public var enabled = true
    /// The sidebar lists the last build that loaded declared, so a window shows their segments before the artifact builds again.
    public var lists: [Mount] = []
    /// The hash of the manifest the user approved. Any other manifest opens on the approval page.
    public var manifestHash: String?
    /// What the manifest of `manifestHash` declared, nil before any approval.
    public var approved: Approved?
    /// The sources the user vouched for, letting Claude read and drive the applet while they still match: the hash of applet.json
    /// and of each compiled Swift file, by path inside the folder. Nil when the user did not vouch for it.
    public var vouch: [String: String]?
    /// What the person granted a Dock applet, which runs in its own process. Such an applet runs whatever its manifest says, with the
    /// part of these grants the manifest still declares; nil for every other folder.
    public var granted: [String: LocalArtifact.Manifest.Options]?
    /// The applet's `ask` calls on the last day it made one.
    public var asked: Asked?

    /// Makes an entry; the defaults are an enabled artifact with no approval.
    public init(enabled: Bool = true, lists: [Mount] = [], manifestHash: String? = nil, approved: Approved? = nil, vouch: [String: String]? = nil, granted: [String: LocalArtifact.Manifest.Options]? = nil, asked: Asked? = nil) {
      self.enabled = enabled
      self.lists = lists
      self.manifestHash = manifestHash
      self.approved = approved
      self.vouch = vouch
      self.granted = granted
      self.asked = asked
    }
  }

  /// The capabilities and fetch hosts of an approved manifest, so the page for a changed one can mark what it adds.
  public struct Approved: Codable, Equatable, Sendable {
    /// The capabilities the approved manifest declared.
    public var capabilities: Set<AppletCapability>
    /// The hosts the approved manifest declared for `fetch`.
    public var hosts: Set<String>

    /// Records the capabilities and hosts of `grants`.
    public init(_ grants: AppletGrants) {
      capabilities = grants.capabilities
      hosts = Set(grants.hosts)
    }

    /// The capabilities of `grants` this approval did not cover: one it lacks, or `fetch` with a host it lacks.
    public func added(in grants: AppletGrants) -> Set<AppletCapability> {
      var added = grants.capabilities.subtracting(capabilities)

      if grants.capabilities.contains(.fetch), !Set(grants.hosts).isSubset(of: hosts) {
        added.insert(.fetch)
      }

      return added
    }
  }

  /// How many `ask` calls an applet may make a day. A day starts at local midnight.
  public static let dailyAsks = 50

  /// Each folder's entry, keyed by ``key(for:)``.
  public var artifacts: [String: Entry] = [:]

  /// Makes a registry with the given entries.
  public init(artifacts: [String: Entry] = [:]) { self.artifacts = artifacts }

  /// The registry's file in `library`. A missing file is an empty registry, which approves nothing.
  public static func file(in library: URL) -> StoreFile<ArtifactRegistry> { StoreFile(library.appending(path: "registry.json")) }

  /// The key of a folder's entry: its real path, so another spelling of the same folder finds the same entry.
  public static func key(for folder: URL) -> String { LocalArtifact.canonicalFolder(folder).path }

  /// The folder Theseus may serve the artifact from, nil when it may not. Every check reads the folder as it is now.
  ///
  /// A page is served from the folder's real path when its index.html is a file inside it and its manifest declares no
  /// capabilities. A folder recorded here as an applet is the user's: its page is served only while the user vouches for it
  /// and its approval is on.
  ///
  /// An applet is served while its manifest reads and its approval is on: the approved manifest for an applet in a project, or any
  /// manifest for a Dock applet.
  public func mayServe(_ folder: URL, as kind: Kind) -> URL? {
    switch kind {
    case .page:
      let resolved = folder.resolvingSymlinksInPath().standardizedFileURL
      let index = resolved.appending(path: "index.html")
      let indexPath = index.resolvingSymlinksInPath().path

      do {
        let recorded = artifacts[Self.key(for: resolved)] != nil
        // A folder recorded as an applet the user did not vouch for stays the user's, so it is not served to Claude's browser.
        guard !recorded || isVouched(resolved),
              indexPath.hasPrefix(resolved.path + "/"),
              try index.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }

        let check = try ManifestCheck(folder: resolved)
        guard check.grants.capabilities.isEmpty, check.grants.unknown.isEmpty else { return nil }
        guard !recorded || approval(of: resolved, check: check) == .on else { return nil }

        return resolved
      } catch {
        return nil
      }
    case .applet:
      return approval(of: folder) == .on ? LocalArtifact.canonicalFolder(folder) : nil
    }
  }

  /// Whether the artifact in `folder` may run, reading its manifest now, so one changed outside Theseus takes effect at once.
  public func approval(of folder: URL) -> AppletApproval {
    let manifest: Data

    do {
      manifest = try LocalArtifact.manifestData(in: folder)
    } catch {
      log.error("Artifact manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return approval(of: folder, check: nil)
    }

    do {
      return approval(of: folder, check: try ManifestCheck(data: manifest))
    } catch {
      return approval(of: folder, check: nil)
    }
  }

  /// Counts one `ask` call from the artifact in `folder` on `date` as `.counted`. Refuses it as `.spent` once the artifact made
  /// `dailyAsks` calls that day, and as `.unrecorded` for an artifact with no entry, which has no approval.
  public mutating func spendAsk(by folder: URL, on date: Date) -> AskOutcome {
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
    let today = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    let key = Self.key(for: folder)
    guard let entry = artifacts[key] else { return .unrecorded }

    let count = entry.asked?.day == today ? entry.asked?.count ?? 0 : 0
    guard count < Self.dailyAsks else { return .spent }

    artifacts[key]?.asked = Asked(day: today, count: count + 1)
    return .counted
  }

  /// Records the user's approval of a manifest. `vouch` holds the sources the user vouched for, nil when the user did not.
  public mutating func recordApproval(of folder: URL, manifestHash: String, grants: AppletGrants, vouch: [String: String]?) {
    let key = Self.key(for: folder)
    artifacts[key, default: Entry()].manifestHash = manifestHash
    artifacts[key]?.approved = Approved(grants)
    artifacts[key]?.vouch = vouch
  }

  /// Whether Claude may read and drive the artifact: the user vouched for it and every source still matches. A folder whose sources
  /// do not read never counts.
  public func isVouched(_ folder: URL) -> Bool {
    let folder = LocalArtifact.canonicalFolder(folder)
    guard let vouch = artifacts[folder.path]?.vouch else { return false }

    do {
      return try LocalArtifact.sourceHashes(in: folder) == vouch
    } catch {
      log.error("Sources of \(folder.path, privacy: .public) not checked: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  /// Whether the user vouched for the artifact and a source changed since outside Claude, so only the user can vouch for it again.
  public func vouchIsStale(_ folder: URL) -> Bool { artifacts[Self.key(for: folder)]?.vouch != nil && !isVouched(folder) }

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

  /// Whether the artifact in `folder` may run, given its manifest now, nil when that does not read or decode.
  public func approval(of folder: URL, check: ManifestCheck?) -> AppletApproval {
    guard let check, let entry = artifacts[Self.key(for: folder)] else { return .unapproved }

    // A Dock applet keeps running through any change to its manifest; what the change asks for waits in `pendingGrants`.
    if entry.granted == nil {
      guard entry.manifestHash == check.hash, check.grants.unknown.isEmpty else { return .unapproved }
    }

    return entry.enabled ? .on : .off
  }

  /// What a Dock applet may use now: each granted capability its manifest still declares, and for `fetch` the declared hosts that
  /// were granted. Nil for any other folder.
  public func appletGrants(of folder: URL, manifest: LocalArtifact.Manifest) -> AppletGrants? {
    guard let granted = artifacts[Self.key(for: folder)]?.granted else { return nil }

    var kept: [String: LocalArtifact.Manifest.Options] = [:]

    for (name, options) in manifest.capabilities ?? [:] {
      guard let grant = granted[name] else { continue }

      kept[name] = name == AppletCapability.fetch.rawValue ? .init(hosts: (options.hosts ?? []).filter { (grant.hosts ?? []).contains($0) }) : options
    }

    return AppletGrants(declared: kept)
  }

  /// What a Dock applet's manifest declares beyond its grants, which waits for the person's click: a capability not granted, or
  /// `fetch` hosts not granted. Empty for any other folder.
  public func pendingGrants(of folder: URL, manifest: LocalArtifact.Manifest) -> [String: LocalArtifact.Manifest.Options] {
    guard let granted = artifacts[Self.key(for: folder)]?.granted else { return [:] }

    var pending: [String: LocalArtifact.Manifest.Options] = [:]

    for (name, options) in manifest.capabilities ?? [:] {
      guard let grant = granted[name] else {
        pending[name] = options
        continue
      }

      let hosts = (options.hosts ?? []).filter { !(grant.hosts ?? []).contains($0) }

      if name == AppletCapability.fetch.rawValue, !hosts.isEmpty { pending[name] = .init(hosts: hosts) }
    }

    return pending
  }
}

/// Whether an applet may build and load. An unapproved one shows the approval page and builds nothing.
public enum AppletApproval: Equatable, Sendable {
  case unapproved, off, crashed, on
}
