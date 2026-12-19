import CryptoKit
import Foundation

/// A `theseus://github.com/<owner>/<repo>/<path>?ref=<ref>` address naming an app folder in a public GitHub repo. With no `ref` the
/// repo's default branch is meant.
public struct AppLink: Equatable, Sendable {
  public let owner: String
  public let repo: String
  /// The app folder's path in the repo, empty for its root.
  public let path: String
  public let ref: String?

  public static let scheme = "theseus"
  public static let host = "github.com"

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

  /// The address without `ref`, which names the app whatever commit it is at.
  public var address: String { "\(Self.scheme)://\(Self.host)/\(owner)/\(repo)\(path.isEmpty ? "" : "/" + path)" }

  /// GitHub repository names ignore case; a folder inside the repository does not.
  public func matchesAddress(_ address: String) -> Bool {
    guard let url = URL(string: address), url.query == nil, url.fragment == nil,
          let other = Self(url), other.address == address else { return false }

    return owner.lowercased() == other.owner.lowercased() && repo.lowercased() == other.repo.lowercased() && path == other.path
  }

  /// 16 hex characters of the SHA-256 of host, owner, repo and path, so one app keeps one folder across updates. Owner and repo are
  /// lowercased, as GitHub ignores their case.
  public var id: String {
    let key = [Self.host, owner.lowercased(), repo.lowercased(), path].joined(separator: "/")
    return SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
  }

  /// The app's folder in the library, and the folder that holds it beside `source.json`.
  public var entry: URL { LocalArtifacts.library.appending(path: id, directoryHint: .isDirectory) }
  public var folder: URL { entry.appending(path: "app", directoryHint: .isDirectory) }
}

/// Where a linked app came from, kept beside its folder in the library, outside the app's reach.
public struct AppSource: Codable, Equatable, Sendable {
  /// The link without its ref.
  public var address: String
  public var ref: String?
  public var commit: String
  public var resolvedRef: String?
  public var isDefaultBranch: Bool?
  /// Set once the user's agent edited the app, which then stops taking updates.
  public var edited: Bool

  public init(address: String, ref: String?, commit: String, resolvedRef: String? = nil, isDefaultBranch: Bool? = nil, edited: Bool = false) {
    self.address = address
    self.ref = ref
    self.commit = commit
    self.resolvedRef = resolvedRef
    self.isDefaultBranch = isDefaultBranch
    self.edited = edited
  }

  public static func file(in entry: URL) -> URL { entry.appending(path: "source.json") }

  /// The source of the app in `folder`, nil for one that did not come from a link.
  public static func read(appFolder folder: URL, library: URL = LocalArtifacts.library) throws -> AppSource? {
    let folder = folder.resolvingSymlinksInPath().standardizedFileURL
    let entry = folder.deletingLastPathComponent()
    let library = library.resolvingSymlinksInPath().standardizedFileURL
    guard folder.lastPathComponent.caseInsensitiveCompare("app") == .orderedSame,
          entry.deletingLastPathComponent().path.caseInsensitiveCompare(library.path) == .orderedSame else { return nil }

    let file = file(in: entry)

    do {
      return try JSONDecoder().decode(AppSource.self, from: Data(contentsOf: file))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  public func write(in entry: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(self).write(to: Self.file(in: entry), options: .atomic)
  }

  public func matchesRef(of other: Self) -> Bool { ref == other.ref && resolvedRef == other.resolvedRef && isDefaultBranch == other.isDefaultBranch }

  public var shortCommit: String { String(commit.prefix(7)) }
}
