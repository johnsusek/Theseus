import Foundation
import TheseusStorage

/// What the user decided about each artifact folder, by its real path: whether it may run and with what grants, whether it is on,
/// what it last declared, whether the user lets Claude read and drive it, and how many questions it asked today. It lives in one
/// file outside projects, so a cloned repo cannot edit it. Where an app came from is not kept here: its source.json beside the app
/// folder in the library says so, and an entry that is forgotten or never written cannot make a linked app look made here.
public struct ArtifactRegistry: Codable, Equatable, Sendable {
  /// What Theseus serves from an artifact folder: a web page through `artifact://`, or a native artifact's builds, data and answers.
  public enum Kind: Sendable {
    case page, native
  }

  /// What became of one `ask` call: counted against the day's allowance, refused because the day's allowance is spent, or refused
  /// because the artifact has no entry.
  public enum AskOutcome: Equatable, Sendable {
    case counted, spent, unrecorded
  }

  /// The questions an app asked on one day.
  public struct Asked: Codable, Equatable, Sendable {
    /// The day as `yyyy-MM-dd`.
    public var day: String
    public var count: Int
  }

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
    /// The app's `ask` calls on the last day it made one.
    public var asked: Asked?

    public init(enabled: Bool = true, crashed: Bool = false, lists: [Mount] = [], manifestHash: String? = nil, approved: Approved? = nil, vouch: [String: String]? = nil, granted: [String: LocalArtifact.Manifest.Options]? = nil, asked: Asked? = nil) {
      self.enabled = enabled
      self.crashed = crashed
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
    public var capabilities: Set<ArtifactCapability>
    public var hosts: Set<String>

    public init(_ grants: AppGrants) {
      capabilities = grants.capabilities
      hosts = Set(grants.hosts)
    }

    /// The capabilities of `grants` this approval did not cover: one it lacks, or `fetch` with a host it lacks.
    public func added(in grants: AppGrants) -> Set<ArtifactCapability> {
      var added = grants.capabilities.subtracting(capabilities)

      if grants.capabilities.contains(.fetch), !Set(grants.hosts).isSubset(of: hosts) {
        added.insert(.fetch)
      }

      return added
    }
  }

  /// How many `ask` calls an app may make a day. A day starts at local midnight.
  public static let dailyAsks = 50

  public var artifacts: [String: Entry] = [:]

  public init(artifacts: [String: Entry] = [:]) { self.artifacts = artifacts }

  /// The registry's file in `library`. A missing file is an empty registry, which approves nothing.
  public static func file(in library: URL) -> StoreFile<ArtifactRegistry> { StoreFile(library.appending(path: "registry.json")) }

  /// The key of a folder's entry: its real path, so another spelling of the same folder finds the same entry.
  public static func key(for folder: URL) -> String { LocalArtifact.canonicalFolder(folder).path }

  /// The folder Theseus may serve the artifact from, nil when it may not. Every check reads the folder as it is now.
  ///
  /// A page is served from the folder's real path when its index.html is a file inside it, its manifest declares no capabilities and
  /// it did not come from a link. A folder recorded here as a native artifact is the user's: its page is served only while the user
  /// vouches for it and its approval is on.
  ///
  /// A native artifact is served while its manifest reads and its approval is on: the approved manifest for an artifact, or any
  /// manifest for an app in its own process.
  public func mayServe(_ folder: URL, as kind: Kind, library: URL = LocalArtifacts.library) -> URL? {
    switch kind {
    case .page:
      let resolved = folder.resolvingSymlinksInPath().standardizedFileURL
      let index = resolved.appending(path: "index.html")
      let indexPath = index.resolvingSymlinksInPath().path

      do {
        let recorded = artifacts[Self.key(for: resolved)] != nil
        // A folder recorded as a native artifact the user did not vouch for stays the user's, so it is not served to Claude's browser.
        guard !recorded || isVouched(resolved, library: library),
              indexPath.hasPrefix(resolved.path + "/"),
              try index.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }

        // AppSource resolves symlinks first, so the check's source covers every spelling of the folder.
        let check = try ManifestCheck(folder: resolved, library: library)
        guard check.grants.capabilities.isEmpty, check.grants.unknown.isEmpty, try check.source() == nil else { return nil }
        guard !recorded || approval(of: resolved, check: check) == .on else { return nil }

        return resolved
      } catch {
        return nil
      }
    case .native:
      return approval(of: folder, library: library) == .on ? LocalArtifact.canonicalFolder(folder) : nil
    }
  }

  /// Whether the artifact in `folder` may run, reading its manifest now, so one changed outside Theseus takes effect at once.
  public func approval(of folder: URL, library: URL = LocalArtifacts.library) -> ArtifactApproval {
    let manifest: Data

    do {
      manifest = try LocalArtifact.manifestData(in: folder)
    } catch {
      log.error("Artifact manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return approval(of: folder, check: nil)
    }

    do {
      return approval(of: folder, check: try ManifestCheck(data: manifest, folder: folder, library: library))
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

  /// Whether the artifact in `folder` may run, given its manifest now, nil when that does not read or decode.
  public func approval(of folder: URL, check: ManifestCheck?) -> ArtifactApproval {
    guard let check, let entry = artifacts[Self.key(for: folder)] else { return .unapproved }

    // An app keeps running through any change to its manifest; what the change asks for waits in `pendingGrants`.
    if entry.granted == nil {
      guard entry.manifestHash == check.hash else { return .unapproved }

      do {
        guard try check.refusal() == nil else { return .unapproved }
      } catch {
        return .unapproved
      }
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

      kept[name] = name == ArtifactCapability.fetch.rawValue ? .init(hosts: (options.hosts ?? []).filter { (grant.hosts ?? []).contains($0) }) : options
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

      if name == ArtifactCapability.fetch.rawValue, !hosts.isEmpty { pending[name] = .init(hosts: hosts) }
    }

    return pending
  }
}

/// Whether a native artifact may build and load. An unapproved one shows the approval page and builds nothing.
public enum ArtifactApproval: Equatable, Sendable {
  case unapproved, off, crashed, on
}
