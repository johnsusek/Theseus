import Foundation
import Subprocess
import System

/// Fetches a linked applet with git. `ls-remote` resolves the link's ref to a commit; a shallow fetch without file contents brings that
/// commit's trees, whose listing of the applet folder is checked before a sparse checkout writes only its Swift, JSON and Markdown files.
/// Git runs with no user or system config, credentials, prompts or hooks, over HTTPS alone, and nothing it fetches runs or compiles.
public struct AppletDownload: Sendable {
  private static let listingLimit = 8 << 20
  private static let timeLimit: Duration = .seconds(120)
  /// Git in a process group of its own, killed as a group when a limit stops it, so the fetches it starts (checkout fetches the
  /// folder's files in a child git) stop with it.
  private static let processGroup = {
    var options = PlatformOptions()
    options.processGroupID = 0
    options.teardownSequence = [.send(signal: .kill, toProcessGroup: true, allowedDurationToNextStep: .zero)]
    return options
  }()
  /// Where git fetches a link from: its HTTPS remote, or a local repository in a test.
  let remote: @Sendable (AppletLink) -> URL
  /// The most bytes one download may write to its staging folder, 250 MiB outside tests.
  let downloadLimit: Int

  /// Makes a downloader that fetches each link from its HTTPS remote.
  public init() { self.init(remote: { $0.remote }) }

  init(remote: @escaping @Sendable (AppletLink) -> URL, downloadLimit: Int = 250 << 20) {
    self.remote = remote
    self.downloadLimit = downloadLimit
  }

  /// The checked-out applet folder at the link's commit: the folder holding the repository's files, and the commit.
  public struct Staged: Sendable {
    /// The folder holding the repository's checked-out files.
    public var root: URL
    /// The commit's hash.
    public var commit: String
    /// The staging folder to remove once the files are copied.
    public var staging: URL
  }

  /// Resolves the link's branch or tag, or the default branch when it names none, to a commit. A branch wins over a tag of the same name.
  public func source(of link: AppletLink) async throws -> AppletSource {
    let url = remote(link)
    let patterns = link.ref.map { ["HEAD", "refs/heads/\($0)", "refs/tags/\($0)", "refs/tags/\($0)^{}"] } ?? ["HEAD"]
    let listing = try await git(["ls-remote", "--symref", url.absoluteString] + patterns, link: link, url: url)
    var head: String?
    var refs: [String: String] = [:]

    // ls-remote matches patterns against the ends of names, so only exact names are looked up below.
    for line in listing.split(separator: "\n") {
      let fields = line.split(separator: "\t").map(String.init)
      guard fields.count == 2 else { continue }

      if fields[0].hasPrefix("ref: ") {
        if fields[1] == "HEAD" { head = String(fields[0].dropFirst(5)) }
      } else {
        refs[fields[1]] = fields[0].lowercased()
      }
    }

    let invalid = AppletImport.Refusal(String(localized: .appletDownloadRefInvalid(address: link.address)))
    let candidates = link.ref.map { ["refs/heads/\($0)", "refs/tags/\($0)"] } ?? [head].compactMap { $0 }

    for resolved in candidates {
      guard let tip = link.ref == nil ? refs["HEAD"] : refs[resolved] else { continue }

      let commit = refs[resolved + "^{}"] ?? tip
      let name = resolved.hasPrefix("refs/heads/") ? resolved.dropFirst(11) : resolved.hasPrefix("refs/tags/") ? resolved.dropFirst(10) : ""
      guard AppletLink.isCommitID(commit), AppletLink.isSafeRef(String(name)) else { throw invalid }

      return AppletSource(address: link.address, ref: link.ref, commit: commit, resolvedRef: resolved, isDefaultBranch: resolved == head)
    }

    throw AppletImport.Refusal(String(localized: .appletDownloadRefMissing(address: link.address, name: link.ref ?? "HEAD")))
  }

  /// Fetches `source`'s ref, checks that it still names `source`'s commit and that the applet folder holds only plain files, then checks
  /// out the folder's Swift, JSON and Markdown files.
  public func stage(_ link: AppletLink, source: AppletSource) async throws -> Staged {
    let staging = FileManager.default.temporaryDirectory.appending(path: "theseus-applet-\(UUID().uuidString)", directoryHint: .isDirectory)
    let tree = staging.appending(path: "repo", directoryHint: .isDirectory)
    let url = remote(link)

    do {
      try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
      _ = try await git(["init", "-q", "--template="], link: link, url: url, staging: staging)
      _ = try await git(["fetch", "-q", "--depth", "1", "--filter=blob:none", "--no-tags", "--no-recurse-submodules", url.absoluteString, "+\(source.resolvedRef):refs/theseus/fetched"], link: link, url: url, staging: staging)

      let fetched = try await git(["rev-parse", "--verify", "--end-of-options", "refs/theseus/fetched^{commit}"], link: link, url: url, staging: staging)
      guard fetched.trimmingCharacters(in: .whitespacesAndNewlines) == source.commit else { throw AppletImport.Refusal(String(localized: .appletDownloadMoved)) }

      let pathspec = link.path.isEmpty ? [] : ["--", link.path]
      let listing = try await git(["ls-tree", "-r", "-z", "--full-tree", source.commit] + pathspec, link: link, url: url, staging: staging,
                                  limit: Self.listingLimit, overflow: String(localized: .appletDownloadListing))

      try Self.check(listing, path: link.path)

      let folder = link.path.isEmpty ? "" : "/" + link.path
      _ = try await git(["sparse-checkout", "set", "--no-cone"] + AppletImport.kept.sorted().map { "\(folder)/**/*.\($0)" }, link: link, url: url, staging: staging)
      _ = try await git(["checkout", "-q", "--no-recurse-submodules", "--detach", source.commit], link: link, url: url, staging: staging)

      return Staged(root: tree, commit: source.commit, staging: staging)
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

  /// Refuses a folder listing with a symbolic link or submodule, or with more entries than an applet could use.
  private static func check(_ listing: String, path: String) throws {
    let entries = listing.split(separator: "\0")
    guard !entries.isEmpty else { throw AppletImport.Refusal(String(localized: .appletDownloadFolderMissing(path: path.isEmpty ? "/" : path))) }
    guard entries.count <= AppletImport.fileLimit * 4 else { throw AppletImport.Refusal(String(localized: .appletDownloadEntryCount)) }

    // Each entry is `<mode> <type> <object>\t<path>`; a regular or executable file is the only kind an applet folder may hold.
    for entry in entries where !entry.hasPrefix("100644 blob ") && !entry.hasPrefix("100755 blob ") {
      throw AppletImport.Refusal(String(localized: .appletDownloadSpecialFile))
    }
  }

  /// Runs git hardened: only `url`'s protocol, no config, credentials, prompts, hooks or submodules, redirects on the first request
  /// alone, and every fetched object checked. With `staging` it works in that folder's repository and stops once the folder passes
  /// ``downloadLimit``; every run stops at ``timeLimit``. Output past `limit` refuses with `overflow`, or a general message.
  private func git(_ arguments: [String], link: AppletLink, url: URL, staging: URL? = nil, limit: Int = 1 << 20, overflow: String? = nil) async throws -> String {
    var flags = ["-c", "protocol.allow=never", "-c", "protocol.\(url.scheme ?? "https").allow=always", "-c", "http.followRedirects=initial", "-c", "credential.helper=",
                 "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "core.symlinks=false", "-c", "transfer.fsckObjects=true",
                 "-c", "submodule.recurse=false", "-c", "init.defaultBranch=main", "-c", "advice.detachedHead=false", "--literal-pathspecs"]
    if let staging { flags += ["--git-dir=\(staging.appending(path: "git").path)", "--work-tree=\(staging.appending(path: "repo").path)"] }

    let command = flags + arguments
    // Without a staging folder git looks for a repository from its working directory up, so it starts in an empty root-owned folder.
    let directory = FilePath(staging?.path ?? "/var/empty")
    let tooLarge = AppletImport.Refusal(String(localized: .appletDownloadDownloadSize(limit: downloadLimit >> 20)))
    let tooLong = AppletImport.Refusal(overflow ?? String(localized: .appletDownloadOutput(address: link.address)))

    let finished = try await withThrowingTaskGroup { group in
      group.addTask {
        do {
          return try await Subprocess.run(.path("/usr/bin/git"), arguments: Arguments(command), environment: .custom(AppletVersions.environment), workingDirectory: directory,
                                          platformOptions: Self.processGroup, output: .string(limit: limit), error: .string(limit: 1 << 16))
        } catch let error as SubprocessError where error.code == .outputLimitExceeded {
          throw tooLong
        }
      }
      group.addTask {
        try await Task.sleep(for: Self.timeLimit)
        throw AppletImport.Refusal(String(localized: .appletDownloadTimeLimit(seconds: Int(Self.timeLimit.components.seconds))))
      }
      if let staging {
        group.addTask {
          while true {
            try await Task.sleep(for: .milliseconds(250))
            guard Self.size(of: staging) <= downloadLimit else { throw tooLarge }
          }
        }
      }

      defer { group.cancelAll() }

      return try await group.next()!
    }

    guard case .exited(0) = finished.terminationStatus else {
      let printed = finished.standardError
      // Git asks for a user name when a host answers 401, which is how GitHub and GitLab answer for a private or missing repository.
      if printed.contains("could not read Username") { throw AppletImport.Refusal(String(localized: .appletDownloadNotPublic(address: link.address))) }

      // Git's own verdict is its last line; the server writes the `remote:` lines before it, as many as it likes.
      let reason = printed.split(whereSeparator: \.isNewline).last.map { String($0.trimmingCharacters(in: .whitespaces).prefix(300)) } ?? ""
      throw AppletImport.Refusal(String(localized: .appletDownloadGit(address: link.address, reason: reason.isEmpty ? "git \(arguments[0])" : reason)))
    }

    guard let staging, Self.size(of: staging) > downloadLimit else { return finished.standardOutput }

    throw tooLarge
  }

  /// The bytes the files under `folder` take on disk.
  private static func size(of folder: URL) -> Int {
    guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }

    var total = 0

    for case let item as URL in items {
      do {
        total += try item.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0
      } catch {
        // Git renames its temporary packs as it goes, so a file can vanish between listing and reading.
        continue
      }
    }

    return total
  }
}
