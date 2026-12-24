import Foundation
import TheseusStorage

/// A `theseus://github.com/<owner>/<repo>/<path>?ref=<ref>` address naming an applet folder in a public GitHub repo. With no `ref` the
/// repo's default branch is meant.
public struct AppletLink: Equatable, Sendable {
  /// The repo's owner on GitHub.
  public let owner: String
  /// The repo's name.
  public let repo: String
  /// The applet folder's path in the repo, empty for its root.
  public let path: String
  /// The branch or tag the link names, nil for the default branch.
  public let ref: String?

  /// The URL scheme of applet links.
  public static let scheme = "theseus"
  /// The one host applet links name.
  public static let host = "github.com"

  /// Parses an applet link; nil when the scheme or host differs, a path part is not a plain name, or `ref` is unsafe or a commit id.
  public init?(_ url: URL) {
    guard url.scheme == Self.scheme, url.host() == Self.host, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }

    // The encoded path, so an escaped slash or dot is refused rather than decoded into a path part.
    let components = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
    guard components.count >= 2, components.allSatisfy(Self.isPlainName) else { return nil }

    let ref = parts.queryItems?.first { $0.name == "ref" }?.value
    if let ref {
      let components = ref.split(separator: "/", omittingEmptySubsequences: false)
      guard !ref.hasPrefix("-"), !ref.hasPrefix("refs/"), !ref.contains(".."), !Self.isCommitID(ref),
            components.allSatisfy({ !$0.hasPrefix(".") && !$0.hasSuffix(".") && !$0.hasSuffix(".lock") && Self.isPlainName(String($0)) }) else { return nil }
    }

    owner = components[0]
    repo = components[1]
    path = components.dropFirst(2).joined(separator: "/")
    self.ref = ref
  }

  /// A path part with no `.`, `..`, slash or control characters, which GitHub owner, repo and folder names never need.
  private static func isPlainName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
  }

  static func isCommitID(_ value: String) -> Bool { value.utf8.count == 40 && value.allSatisfy { $0.isASCII && $0.isHexDigit } }

  /// The address without `ref`, which names the applet whatever commit it is at.
  public var address: String { "\(Self.scheme)://\(Self.host)/\(owner)/\(repo)\(path.isEmpty ? "" : "/" + path)" }

  /// GitHub repository names ignore case; a folder inside the repository does not.
  public func matchesAddress(_ address: String) -> Bool {
    guard let url = URL(string: address), url.query == nil, url.fragment == nil,
          let other = Self(url), other.address == address else { return false }

    return owner.lowercased() == other.owner.lowercased() && repo.lowercased() == other.repo.lowercased() && path == other.path
  }

  /// 16 hex characters of the SHA-256 of host, owner, repo and path, so one applet keeps one folder across updates. Owner and repo are
  /// lowercased, as GitHub ignores their case.
  public var id: String { LocalArtifact.folderId([Self.host, owner.lowercased(), repo.lowercased(), path].joined(separator: "/")) }

  /// The library entry that holds the applet's folder beside `source.json`, and the applet's folder.
  public var entry: URL { LocalArtifacts.library.appending(path: id, directoryHint: .isDirectory) }
  /// The applet's folder, `applet/` inside ``entry``.
  public var folder: URL { entry.appending(path: "applet", directoryHint: .isDirectory) }
}

/// Where a linked applet came from, kept beside its folder in the library, outside the applet's reach.
public struct AppletSource: Codable, Equatable, Sendable {
  /// The link without its ref.
  public var address: String
  /// The branch or tag the link named, nil for the default branch.
  public var ref: String?
  /// The commit the applet's files came from.
  public var commit: String
  /// The full ref GitHub resolved, such as `refs/heads/main`; nil when it was not checked.
  public var resolvedRef: String?
  /// Whether `resolvedRef` is the repo's default branch; nil when it was not checked.
  public var isDefaultBranch: Bool?
  /// Set once the user's agent edited the applet, which then stops taking updates.
  public var edited: Bool

  /// Makes a source record; `edited` starts false.
  public init(address: String, ref: String?, commit: String, resolvedRef: String? = nil, isDefaultBranch: Bool? = nil, edited: Bool = false) {
    self.address = address
    self.ref = ref
    self.commit = commit
    self.resolvedRef = resolvedRef
    self.isDefaultBranch = isDefaultBranch
    self.edited = edited
  }

  /// The `source.json` file in a library entry.
  public static func file(in entry: URL) -> URL { entry.appending(path: "source.json") }

  /// The source of the applet in `folder`, nil for one that did not come from a link.
  public static func read(appletFolder folder: URL, library: URL = LocalArtifacts.library) throws -> AppletSource? {
    let folder = folder.resolvingSymlinksInPath().standardizedFileURL
    let entry = folder.deletingLastPathComponent()
    let library = library.resolvingSymlinksInPath().standardizedFileURL
    guard folder.lastPathComponent.caseInsensitiveCompare("applet") == .orderedSame,
          entry.deletingLastPathComponent().path.caseInsensitiveCompare(library.path) == .orderedSame else { return nil }

    return try StoreFile(file(in: entry)).read()
  }

  /// Writes the record to `source.json` in `entry`.
  public func write(in entry: URL) throws { try StoreFile(Self.file(in: entry)).write(self) }

  /// Whether `other` names and resolved the same ref, whatever commit it is at.
  public func matchesRef(of other: Self) -> Bool { ref == other.ref && resolvedRef == other.resolvedRef && isDefaultBranch == other.isDefaultBranch }

  /// The first 7 characters of ``commit``.
  public var shortCommit: String { String(commit.prefix(7)) }
}
