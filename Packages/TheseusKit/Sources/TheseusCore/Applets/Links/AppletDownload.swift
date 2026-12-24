import Foundation
import Subprocess

/// Fetches a linked applet from GitHub: resolves the link's ref to a commit, downloads that commit's tarball and unpacks it in a staging
/// folder. Nothing in it runs or compiles.
public struct AppletDownload: Sendable {
  /// GitHub's REST API. A test passes a `file://` folder laid out the same way.
  public var base: URL
  /// The address of GitHub's REST API, the default ``base``.
  public static let github = URL(string: "https://api.github.com")!
  static let archiveLimit = 50 << 20
  private static let listingLimit = 8 << 20

  /// Makes a downloader that talks to `base`.
  public init(base: URL = Self.github) { self.base = base }

  /// The unpacked repo at the link's commit: the folder holding its files, and the commit.
  public struct Staged: Sendable {
    /// The folder holding the repo's files.
    public var root: URL
    /// The commit's hash.
    public var commit: String
    /// The staging folder to remove once the files are copied.
    public var staging: URL
  }

  private struct Repository: Decodable {
    let full_name: String
    let default_branch: String
  }

  private struct GitReference: Decodable {
    let ref: String
    let object: GitObject
  }

  private struct GitObject: Decodable {
    let type: String
    let sha: String
  }

  private struct AnnotatedTag: Decodable {
    let sha: String
    let object: GitObject
  }

  /// Resolves only exact branch and tag references from the named repository, then pins the download to the commit.
  public func source(of link: AppletLink) async throws -> AppletSource {
    try await source(of: link) { url in
      do {
        return try await get(url, accept: "application/vnd.github+json", limit: 128 << 10)
      } catch let error as HTTPFailure where error.status == 404 {
        return nil
      }
    }
  }

  func source(of link: AppletLink, fetch: (URL) async throws -> Data?) async throws -> AppletSource {
    let repository = repo(link)
    let decoder = JSONDecoder()
    let invalid = AppletImport.Refusal(String(localized: .appletDownloadRefInvalid(address: link.address)))
    guard let metadata = try await fetch(repository) else { throw invalid }

    let details = try decoder.decode(Repository.self, from: metadata)
    guard details.full_name.caseInsensitiveCompare("\(link.owner)/\(link.repo)") == .orderedSame else { throw invalid }

    let defaultBranch = details.default_branch
    let name = link.ref ?? defaultBranch
    let refs = repository.appending(path: "git/ref")

    for namespace in link.ref == nil ? ["heads"] : ["heads", "tags"] {
      let ref = "\(namespace)/\(name)"
      guard let data = try await fetch(refs.appending(path: ref)) else { continue }

      let reference = try decoder.decode(GitReference.self, from: data)
      guard reference.ref == "refs/" + ref else { throw invalid }

      var object = reference.object

      for _ in 0..<8 {
        guard AppletLink.isCommitID(object.sha) else { throw invalid }

        if object.type == "commit" {
          return AppletSource(address: link.address, ref: link.ref, commit: object.sha, resolvedRef: reference.ref, isDefaultBranch: namespace == "heads" && name == defaultBranch)
        }

        guard namespace == "tags", object.type == "tag",
              let data = try await fetch(repository.appending(path: "git/tags").appending(path: object.sha)) else { throw invalid }

        let tag = try decoder.decode(AnnotatedTag.self, from: data)
        guard tag.sha == object.sha else { throw invalid }

        object = tag.object
      }

      throw invalid
    }

    throw AppletImport.Refusal(String(localized: .appletDownloadRefMissing(name: name, address: link.address)))
  }

  /// Downloads and unpacks `commit`.
  public func stage(_ link: AppletLink, commit: String) async throws -> Staged {
    try await stage(link, commit: commit) { url in
      try await get(url, accept: "application/vnd.github+json", limit: Self.archiveLimit)
    }
  }

  func stage(_ link: AppletLink, commit: String, fetch: (URL) async throws -> Data) async throws -> Staged {
    let staging = FileManager.default.temporaryDirectory.appending(path: "theseus-applet-\(UUID().uuidString)", directoryHint: .isDirectory)
    let unpacked = staging.appending(path: "repo", directoryHint: .isDirectory)
    let archive = staging.appending(path: "repo.tar.gz")

    do {
      try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
      try await fetch(repo(link).appending(path: "tarball").appending(path: commit)).write(to: archive)

      let (root, selected) = try await Self.selection(in: archive, path: link.path)
      let result = try await Subprocess.run(.path("/usr/bin/tar"), arguments: ["-xzf", archive.path, "-C", unpacked.path, "--no-same-owner", "--no-same-permissions", "--no-fflags", "--no-mac-metadata", "--no-acls", "--no-xattrs", "--", selected], output: .discarded, error: .string(limit: 1 << 16))

      guard result.terminationStatus.isSuccess else { throw AppletImport.Refusal(String(localized: .appletDownloadUnpack(reason: result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)))) }

      return Staged(root: unpacked.appending(path: root, directoryHint: .isDirectory), commit: commit, staging: staging)
    } catch {
      do {
        try FileManager.default.removeItem(at: staging)
      } catch CocoaError.fileNoSuchFile {
      } catch {
        log.error("Could not remove staging folder \(staging.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }

      throw error
    }
  }

  /// Checks the selected subtree's logical size before tar can create any files, including sparse files.
  private static func selection(in archive: URL, path: String) async throws -> (root: String, selected: String) {
    let listing = try await Subprocess.run(.path("/usr/bin/tar"), arguments: ["-tvzf", archive.path, "--numeric-owner"], environment: .inherit.updating(["LC_ALL": "C"]), output: .string(limit: listingLimit), error: .discarded)
    guard listing.terminationStatus.isSuccess, listing.standardOutput.utf8.count < listingLimit else {
      throw AppletImport.Refusal(String(localized: .appletDownloadListing))
    }

    let lines = listing.standardOutput.split(separator: "\n")
    let layout = AppletImport.Refusal(String(localized: .appletDownloadLayout))
    var root: String?
    var selected: String?
    var bytes = 0
    var importBytes = 0
    var count = 0

    for line in lines {
      // bsdtar prints escaped names after the mode, link count, owner, group, size and three date fields.
      let fields = line.split(separator: " ", maxSplits: 8)
      guard fields.count == 9, let kind = fields[0].first else { throw layout }

      var name = fields[8]
      if kind == "l", let separator = name.range(of: " -> ") { name = name[..<separator.lowerBound] }
      if kind == "h", let separator = name.range(of: " link to ") { name = name[..<separator.lowerBound] }
      if name.hasSuffix("/") { name = name.dropLast() }

      let components = name.split(separator: "/", omittingEmptySubsequences: false)
      guard let top = components.first, !top.isEmpty, top.utf8.allSatisfy({
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
      }), components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw layout }

      if root == nil {
        root = String(top)
        selected = path.isEmpty ? root : "\(top)/\(path)"
      }

      guard String(top) == root, let selected else { throw layout }

      if selected.hasPrefix(String(name) + "/") {
        guard kind == "d" else { throw layout }
        continue
      }

      guard name == selected || name.hasPrefix(selected + "/") else { continue }
      guard kind == "d" || kind == "-" else { throw AppletImport.Refusal(String(localized: .appletDownloadSpecialFile)) }

      count += 1
      guard count <= AppletImport.fileLimit * 4 else { throw AppletImport.Refusal(String(localized: .appletDownloadEntryCount)) }

      if kind == "-" {
        guard let size = Int(fields[4]), size >= 0, size <= archiveLimit - bytes else {
          throw AppletImport.Refusal(String(localized: .appletDownloadExpandedSize))
        }

        bytes += size

        if AppletImport.kept.contains(URL(filePath: String(name)).pathExtension.lowercased()) {
          guard size <= AppletImport.byteLimit - importBytes else { throw AppletImport.byteLimitRefusal }

          importBytes += size
        }
      }
    }

    guard let root, let selected, count > 0 else { throw layout }

    return (root, selected)
  }

  private func repo(_ link: AppletLink) -> URL { base.appending(path: "repos").appending(path: link.owner).appending(path: link.repo) }

  private struct HTTPFailure: LocalizedError {
    let status: Int
    let url: URL

    var errorDescription: String? { String(localized: .appletDownloadHttp(status: status, path: url.path())) }
  }

  private func get(_ url: URL, accept: String, limit: Int) async throws -> Data {
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.setValue(accept, forHTTPHeaderField: "Accept")
    request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")

    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }

    let (bytes, response) = try await session.bytes(for: request)

    if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw HTTPFailure(status: http.statusCode, url: url) }

    let tooLarge = AppletImport.Refusal(String(localized: .appletDownloadDownloadSize(host: url.host() ?? "GitHub", limit: limit / 1024)))
    guard response.expectedContentLength <= limit else { throw tooLarge }

    var data = Data(capacity: Int(max(response.expectedContentLength, 0)))
    var chunk: [UInt8] = []
    chunk.reserveCapacity(1 << 16)

    for try await byte in bytes {
      chunk.append(byte)
      guard chunk.count == 1 << 16 else { continue }

      data.append(contentsOf: chunk)
      chunk.removeAll(keepingCapacity: true)
      guard data.count <= limit else { throw tooLarge }
    }

    data.append(contentsOf: chunk)
    guard data.count <= limit else { throw tooLarge }

    return data
  }
}
