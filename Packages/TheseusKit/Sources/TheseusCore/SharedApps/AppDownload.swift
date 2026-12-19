import Foundation
import Subprocess

/// Fetches a linked app from GitHub: resolves the link's ref to a commit, downloads that commit's tarball and unpacks it in a staging
/// folder. Nothing in it runs or compiles.
public struct AppDownload: Sendable {
  /// GitHub's REST API. A test passes a `file://` folder laid out the same way.
  public var base: URL
  public static let github = URL(string: "https://api.github.com")!
  static let archiveLimit = 50 << 20

  public init(base: URL = Self.github) { self.base = base }

  /// The unpacked repo at the link's commit: the folder holding its files, and the commit.
  public struct Staged: Sendable {
    public var root: URL
    public var commit: String
    /// The staging folder to remove once the files are copied.
    public var staging: URL
  }

  /// The commit the link's ref names now, or the default branch's newest.
  public func commit(of link: AppLink) async throws -> String {
    let url = repo(link).appending(path: "commits").appending(path: link.ref ?? "HEAD")
    let data = try await get(url, accept: "application/vnd.github.sha", limit: 1024)
    let commit = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

    guard commit.count == 40, commit.allSatisfy(\.isHexDigit) else { throw AppImport.Refusal("GitHub did not name a commit for \(link.address).") }

    return commit
  }

  /// Downloads and unpacks `commit`.
  public func stage(_ link: AppLink, commit: String) async throws -> Staged {
    let staging = FileManager.default.temporaryDirectory.appending(path: "theseus-app-\(UUID().uuidString)", directoryHint: .isDirectory)
    let unpacked = staging.appending(path: "repo", directoryHint: .isDirectory)
    let archive = staging.appending(path: "repo.tar.gz")

    try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
    try await get(repo(link).appending(path: "tarball").appending(path: commit), accept: "application/vnd.github+json", limit: Self.archiveLimit).write(to: archive)

    // bsdtar refuses absolute paths and `..` unless told otherwise; links it makes are refused by AppImport.
    let result = try await Subprocess.run(.path("/usr/bin/tar"), arguments: ["-xzf", archive.path, "-C", unpacked.path, "--no-same-owner", "--no-same-permissions"], output: .discarded, error: .string(limit: 1 << 16))

    guard result.terminationStatus.isSuccess else { throw AppImport.Refusal("The repo's archive did not unpack: \(result.standardError.trimmingCharacters(in: .whitespacesAndNewlines))") }

    // GitHub's tarball holds one folder named for the repo and commit.
    let top = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
    guard top.count == 1 else { throw AppImport.Refusal("The repo's archive is not laid out as GitHub's are.") }

    return Staged(root: top[0], commit: commit, staging: staging)
  }

  private func repo(_ link: AppLink) -> URL { base.appending(path: "repos").appending(path: link.owner).appending(path: link.repo) }

  private func get(_ url: URL, accept: String, limit: Int) async throws -> Data {
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.setValue(accept, forHTTPHeaderField: "Accept")
    request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")

    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }

    let (bytes, response) = try await session.bytes(for: request)

    if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw AppImport.Refusal("GitHub answered \(http.statusCode) for \(url.path()).") }

    var data = Data()

    for try await byte in bytes {
      data.append(byte)

      guard data.count <= limit else { throw AppImport.Refusal("The download from \(url.host() ?? "GitHub") passed its size limit.") }
    }

    return data
  }
}
