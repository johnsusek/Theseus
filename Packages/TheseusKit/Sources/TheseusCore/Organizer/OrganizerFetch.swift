import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Subprocess
import System

/// What is published for the installed CLI, locked skills and marketplace plugins, from `cache` when it is under a day old. A fetch
/// that reached every source is cached; a part that could not be fetched is nil and shows as Offline.
public func publishedUpstream(_ installed: UpstreamCheck.Installed, cache: URL, now: Date = .now) async -> UpstreamCheck.Published {
  do {
    let cached = try JSONDecoder().decode(UpstreamCheck.Published.self, from: Data(contentsOf: cache))
    if now.timeIntervalSince(cached.fetched) < 86400 { return cached }
  } catch CocoaError.fileReadNoSuchFile {
    // Nothing fetched yet.
  } catch {
    log.error("Could not read the upstream cache: \(error.localizedDescription, privacy: .public)")
  }

  async let cliVersion = latestCLIVersion()
  async let folders = skillFolders(installed)
  async let heads = repositoryHeads(installed.pluginRepositories)
  let published = await UpstreamCheck.Published(fetched: now, cliVersion: cliVersion, folders: folders, heads: heads)
  guard published.isComplete else { return published }

  do {
    try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(published).write(to: cache, options: .atomic)
  } catch {
    log.error("Could not write the upstream cache: \(error.localizedDescription, privacy: .public)")
  }

  return published
}

private func json(_ url: URL) async throws -> [String: Any] {
  var request = URLRequest(url: url, timeoutInterval: 15)
  request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

  let (data, response) = try await URLSession.shared.data(for: request)
  guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

  return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
}

private func latestCLIVersion() async -> String? {
  guard let url = URL(string: "https://registry.npmjs.org/@anthropic-ai/claude-code/latest") else { return nil }

  do {
    return try await json(url)["version"] as? String
  } catch {
    log.error("Could not read the newest CLI version: \(error.localizedDescription, privacy: .public)")
    return nil
  }
}

/// One GitHub tree request per repository. Nil when every request failed, so the check reads Offline; a repository that failed
/// alone is left out and its skills are not judged.
private func skillFolders(_ installed: UpstreamCheck.Installed) async -> [String: [String: String]]? {
  let repositories = installed.skillRepositories
  guard !repositories.isEmpty else { return [:] }

  var folders: [String: [String: String]] = [:]
  var failures = 0

  for repository in repositories {
    let wanted = Set(installed.skills.filter { $0.repository == repository }.map(\.folder))

    do {
      guard let url = URL(string: "https://api.github.com/repos/\(repository)/git/trees/HEAD?recursive=1") else { continue }

      folders[repository] = UpstreamCheck.folders(inTree: try await json(url), wanted: wanted)
    } catch {
      failures += 1
      log.error("Could not read the tree of \(repository, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  return failures == repositories.count ? nil : folders
}

/// `git ls-remote <repository> HEAD` for each; nil when every one failed.
private func repositoryHeads(_ repositories: [String]) async -> [String: String]? {
  guard !repositories.isEmpty else { return [:] }

  var heads: [String: String] = [:]

  for repository in repositories {
    do {
      let result = try await run(.path("/usr/bin/git"), arguments: ["ls-remote", repository, "HEAD"], environment: .inherit.updating(["GIT_TERMINAL_PROMPT": "0"]), output: .string(limit: 1 << 16), error: .discarded)
      if result.terminationStatus.isSuccess, let head = result.standardOutput.split(separator: "\t").first { heads[repository] = String(head) }
    } catch {
      log.error("Could not ask \(repository, privacy: .public) for its head: \(error.localizedDescription, privacy: .public)")
    }
  }

  return heads.isEmpty ? nil : heads
}

/// Runs `claude doctor` in `folder` and judges its output.
public func installationCheck(_ installation: ClaudeInstallation, in folder: URL) async -> UserScope.Check {
  do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let result = try await run(.path(FilePath(installation.executable.path)), arguments: ["doctor"], environment: .inherit.updating(["PATH": installation.searchPath]), workingDirectory: FilePath(folder.path), input: .none, output: .string(limit: 1 << 18), error: .string(limit: 1 << 16))
    let output = result.standardOutput + result.standardError
    return UserScope.installationCheck(output: output, succeeded: result.terminationStatus.isSuccess)
  } catch {
    return UserScope.Check(.installationCheck, status: .failed, reason: .text(error.localizedDescription))
  }
}
