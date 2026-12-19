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
    if let ref, ref.isEmpty || ref.hasPrefix("-") || ref.contains("..") || !ref.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-/".contains($0)) }) { return nil }

    owner = components[0]
    repo = components[1]
    path = components.dropFirst(2).joined(separator: "/")
    self.ref = ref
  }

  /// A path part with no `.`, `..`, slash or control characters, which GitHub owner, repo and folder names never need.
  private static func isPlainName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
  }

  /// The address without `ref`, which names the app whatever commit it is at.
  public var address: String { "\(Self.scheme)://\(Self.host)/\(owner)/\(repo)\(path.isEmpty ? "" : "/" + path)" }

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
  /// Set once the user's agent edited the app, which then stops taking updates.
  public var edited: Bool

  public init(address: String, ref: String?, commit: String, edited: Bool = false) {
    self.address = address
    self.ref = ref
    self.commit = commit
    self.edited = edited
  }

  public static func file(in entry: URL) -> URL { entry.appending(path: "source.json") }

  /// The source of the app in `folder`, nil for one that did not come from a link.
  public static func read(appFolder folder: URL) throws -> AppSource? {
    let folder = folder.standardizedFileURL
    let entry = folder.deletingLastPathComponent()
    guard folder.lastPathComponent == "app", entry.deletingLastPathComponent().path == LocalArtifacts.library.standardizedFileURL.path else { return nil }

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

  public var shortCommit: String { String(commit.prefix(7)) }
}
