import Foundation
import TheseusStorage

/// An `applet://<host>/<repository>/<path>?ref=<ref>` address naming an applet folder in a public git repository served over HTTPS. The
/// repository ends at the first path part ending in `.git`, or after two parts when none does, so `github.com/owner/repo/pantry` and
/// `gitlab.com/group/sub/repo.git/pantry` both name the `pantry` folder. With no `ref` the repository's default branch is meant.
public struct AppletLink: Equatable, Sendable {
  /// The host serving the repository, lowercased.
  public let host: String
  /// The repository's path on the host, such as `owner/repo` or `group/sub/repo.git`.
  public let repository: String
  /// The applet folder's path in the repository, empty for its root.
  public let path: String
  /// The branch or tag the link names, nil for the default branch.
  public let ref: String?

  /// The URL scheme of applet links.
  public static let scheme = "applet"

  /// Parses an applet link; nil when the scheme differs, the host is not a public DNS name, a path part is not a plain name, or `ref`
  /// is unsafe or a commit id.
  public init?(_ url: URL) {
    guard url.scheme == Self.scheme, url.user == nil, url.password == nil, url.port == nil, let host = url.host()?.lowercased(), Self.isPublicHost(host),
          let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }

    // The encoded path, so an escaped slash or dot is refused rather than decoded into a path part.
    let components = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
    let end = components.firstIndex { $0.hasSuffix(".git") }.map { $0 + 1 } ?? 2
    guard components.count >= end, components.allSatisfy(Self.isPlainName), components[end - 1] != ".git" else { return nil }

    let ref = parts.queryItems?.first { $0.name == "ref" }?.value
    if let ref, !Self.isSafeRef(ref) { return nil }

    self.host = host
    repository = components[..<end].joined(separator: "/")
    path = components[end...].joined(separator: "/")
    self.ref = ref
  }

  /// A path part with no `.`, `..`, slash or control characters, which repository and folder names never need.
  private static func isPlainName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
  }

  /// A DNS name of two or more labels that is not an IP address or a local name, so a link can't point git at this Mac or its network
  /// by name.
  private static func isPublicHost(_ host: String) -> Bool {
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2, let top = labels.last, !top.allSatisfy(\.isNumber), !["local", "localhost", "internal", "lan", "home", "arpa"].contains(top) else { return false }

    return labels.allSatisfy { label in
      !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-") && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
  }

  static func isCommitID(_ value: String) -> Bool { value.utf8.count == 40 && value.allSatisfy { $0.isASCII && $0.isHexDigit } }

  /// A branch or tag name, without `refs/heads/` or `refs/tags/`, that git can't read as an option, a range or a commit id.
  static func isSafeRef(_ ref: String) -> Bool {
    let components = ref.split(separator: "/", omittingEmptySubsequences: false)
    guard !ref.hasPrefix("-"), !ref.hasPrefix("refs/"), !ref.contains(".."), !isCommitID(ref) else { return false }

    return components.allSatisfy { !$0.hasPrefix(".") && !$0.hasSuffix(".") && !$0.hasSuffix(".lock") && isPlainName(String($0)) }
  }

  /// The address without `ref`, which names the applet whatever commit it is at.
  public var address: String { "\(Self.scheme)://\(host)/\(repository)\(path.isEmpty ? "" : "/" + path)" }

  /// The repository's HTTPS address, which git fetches from.
  public var remote: URL { URL(string: "https://\(host)/\(repository)")! }

  /// Repository paths are compared ignoring case, as GitHub and GitLab do; a folder inside the repository is not.
  public func matchesAddress(_ address: String) -> Bool {
    guard let url = URL(string: address), url.query == nil, url.fragment == nil,
          let other = Self(url), other.address == address else { return false }

    return host == other.host && repository.lowercased() == other.repository.lowercased() && path == other.path
  }

  /// 16 hex characters of the SHA-256 of host, repository and path, so one applet keeps one folder across updates. The repository is
  /// lowercased, as hosts ignore its case.
  public var id: String { Library.Item.folderId([host, repository.lowercased(), path].joined(separator: "/")) }

  /// The library entry that holds the applet's folder beside `source.json`, and the applet's folder.
  public var entry: URL { Library.appletLibrary.appending(path: id, directoryHint: .isDirectory) }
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
  /// The full ref the repository resolved, such as `refs/heads/main`.
  public var resolvedRef: String
  /// Whether `resolvedRef` is the repository's default branch.
  public var isDefaultBranch: Bool
  /// Set once the user's agent edited the applet, which then stops taking updates.
  public var edited: Bool

  /// Makes a source record; `edited` starts false.
  public init(address: String, ref: String?, commit: String, resolvedRef: String, isDefaultBranch: Bool, edited: Bool = false) {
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
  public static func read(appletFolder folder: URL, library: URL = Library.appletLibrary) throws -> AppletSource? {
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
