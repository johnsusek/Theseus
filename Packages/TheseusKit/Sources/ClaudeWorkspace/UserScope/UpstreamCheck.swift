import Foundation

/// Doctor's three checks against what is published: the CLI's version, skills the `skills` CLI locked to a GitHub folder, and
/// plugins installed from a marketplace repository. Reading what is installed and judging it is here; fetching is the app's.
public enum UpstreamCheck {
  /// A skill in `~/.agents/.skill-lock.json`.
  public struct LockedSkill: Sendable, Equatable {
    public let name: String
    /// `owner/repo` on GitHub.
    public let repository: String
    /// The skill's folder in the repository, empty at its root.
    public let folder: String
    /// The folder's git tree hash when it was installed, which the `skills` CLI also compares.
    public let hash: String
  }

  /// A user-scope plugin from a marketplace with a git repository.
  public struct MarketPlugin: Sendable, Equatable {
    public let id: String
    public let name: String
    /// What `git ls-remote` takes.
    public let repository: String
    public let commit: String
  }

  /// What is installed, read from disk.
  public struct Installed: Sendable, Equatable {
    public var skills: [LockedSkill] = []
    public var plugins: [MarketPlugin] = []

    public init() {}

    /// One request per repository.
    public var skillRepositories: [String] { Array(Set(skills.map(\.repository))).sorted() }
    public var pluginRepositories: [String] { Array(Set(plugins.map(\.repository))).sorted() }
  }

  /// What was published when last asked, cached for a day. A nil part could not be fetched.
  public struct Published: Sendable, Equatable, Codable {
    public var fetched: Date
    /// The npm registry's latest `@anthropic-ai/claude-code`.
    public var cliVersion: String?
    /// Each repository's tree hashes by folder, the root under "".
    public var folders: [String: [String: String]]?
    /// Each plugin repository's `HEAD` commit.
    public var heads: [String: String]?

    public init(fetched: Date, cliVersion: String?, folders: [String: [String: String]]?, heads: [String: String]?) {
      self.fetched = fetched
      self.cliVersion = cliVersion
      self.folders = folders
      self.heads = heads
    }

    public var isComplete: Bool { cliVersion != nil && folders != nil && heads != nil }
  }

  public static func installed(config: URL, agents: URL) -> Installed {
    var installed = Installed()
    let lock = jsonObject(at: agents.appending(path: ".skill-lock.json"))["skills"] as? [String: Any] ?? [:]

    for (name, value) in lock {
      guard let entry = value as? [String: Any], entry["sourceType"] as? String == "github", let repository = entry["source"] as? String, let hash = entry["skillFolderHash"] as? String else { continue }

      let folder = ((entry["skillPath"] as? String ?? "SKILL.md") as NSString).deletingLastPathComponent
      installed.skills.append(LockedSkill(name: name, repository: repository, folder: folder, hash: hash))
    }

    let plugins = jsonObject(at: config.appending(path: "plugins/installed_plugins.json"))["plugins"] as? [String: Any] ?? [:]
    let marketplaces = jsonObject(at: config.appending(path: "plugins/known_marketplaces.json"))

    for (id, value) in plugins {
      guard let entry = (value as? [[String: Any]] ?? []).first(where: { $0["scope"] as? String == "user" }), let commit = entry["gitCommitSha"] as? String else { continue }

      let parts = id.split(separator: "@", maxSplits: 1).map(String.init)
      guard parts.count == 2, let source = (marketplaces[parts[1]] as? [String: Any])?["source"] as? [String: Any] else { continue }

      let repository: String? = switch source["source"] as? String {
      case "github": (source["repo"] as? String).map { "https://github.com/\($0).git" }
      case "git": source["url"] as? String
      default: nil
      }

      if let repository { installed.plugins.append(MarketPlugin(id: id, name: parts[0], repository: repository, commit: commit)) }
    }

    installed.skills.sort { $0.name < $1.name }
    installed.plugins.sort { $0.id < $1.id }
    return installed
  }

  /// The three checks: running while nothing is published yet, warning with Offline for a part that could not be fetched.
  /// `running` is the version the probe's `initialize` reported; `probeFailed` says it never will. `config` places the skills' rows.
  public static func checks(_ installed: Installed, published: Published?, running: String?, probeFailed: Bool, config: URL) -> [UserScope.Check] {
    guard let published else { return [.cliUpToDate, .skillsUpToDate, .pluginsUpToDate].map { UserScope.Check($0, status: .running) } }

    let cli: UserScope.Check = if let latest = published.cliVersion {
      if let running {
        UserScope.Check(.cliUpToDate, items: isOlder(running, than: latest) ? [UserScope.Item(running, reason: .newest(latest))] : [])
      } else {
        UserScope.Check(.cliUpToDate, status: probeFailed ? .warning : .running)
      }
    } else {
      UserScope.Check(.cliUpToDate, status: .warning, reason: .offline)
    }

    let skills: UserScope.Check = if let folders = published.folders {
      UserScope.Check(.skillsUpToDate, items: installed.skills.filter { skill in folders[skill.repository]?[skill.folder].map { $0 != skill.hash } ?? false }.compactMap { skill in
        let file = config.appending(path: "skills/\(skill.name)/SKILL.md")
        // The lock also lists skills installed for other agents only.
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }

        return UserScope.Item(skill.name, reason: .text(skill.repository), file: file, kind: .skills, row: file.path)
      })
    } else {
      UserScope.Check(.skillsUpToDate, status: .warning, reason: .offline)
    }

    let plugins: UserScope.Check = if let heads = published.heads {
      UserScope.Check(.pluginsUpToDate, items: installed.plugins.filter { plugin in heads[plugin.repository].map { $0 != plugin.commit } ?? false }.map { plugin in
        UserScope.Item(plugin.name, reason: .text(plugin.repository), kind: .plugins, row: plugin.id)
      })
    } else {
      UserScope.Check(.pluginsUpToDate, status: .warning, reason: .offline)
    }

    return [cli, skills, plugins]
  }

  /// Compares dotted versions number by number, so 2.1.99 is older than 2.1.347.
  static func isOlder(_ version: String, than other: String) -> Bool {
    let numbers = { (text: String) in text.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
    let (left, right) = (numbers(version), numbers(other))

    for index in 0..<max(left.count, right.count) {
      let (first, second) = (index < left.count ? left[index] : 0, index < right.count ? right[index] : 0)
      if first != second { return first < second }
    }

    return false
  }

  /// The tree hashes of the folders `skills` names, from a GitHub `git/trees/HEAD?recursive=1` reply; the root's is the reply's `sha`.
  public static func folders(inTree tree: [String: Any], wanted: Set<String>) -> [String: String] {
    var folders: [String: String] = [:]

    if wanted.contains(""), let sha = tree["sha"] as? String { folders[""] = sha }

    for entry in tree["tree"] as? [[String: Any]] ?? [] {
      guard entry["type"] as? String == "tree", let path = entry["path"] as? String, wanted.contains(path), let sha = entry["sha"] as? String else { continue }

      folders[path] = sha
    }

    return folders
  }
}
