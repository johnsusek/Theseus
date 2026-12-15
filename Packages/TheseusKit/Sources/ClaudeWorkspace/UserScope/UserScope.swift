import Foundation

/// What Claude loads in every folder, read from disk: the user's own files, what claude.ai syncs, the parts of enabled plugins, and
/// managed policy. A missing file or folder is an empty kind; one that exists and cannot be read or parsed is logged and left out.
public struct UserScope: Sendable, Equatable {
  public var instructions: [Instruction] = []
  public var skills: [Skill] = []
  public var subagents: [Subagent] = []
  public var plugins: [Plugin] = []
  public var servers: [Server] = []
  public var hooks: [Hook] = []
  public var permissions: [Permission] = []
  /// What a new conversation holds before its first prompt; nil until the probe answers.
  public var baseline: Baseline?
  /// Doctor's disk and probe checks, in the order Doctor lists them.
  public var checks: [Check] = []

  public init() {}

  /// Where a row comes from: the user's config folder, claude.ai, a plugin by name, the Mac's managed policy, or the CLI itself.
  public enum Source: Sendable, Hashable {
    case personal, claudeAI, managed, builtIn
    case plugin(String)
  }

  /// The table each row belongs to, for a Doctor item's jump to its row.
  public enum Kind: String, Sendable {
    case instructions, skills, subagents, plugins, servers, hooks, permissions
  }

  public struct Instruction: Sendable, Equatable, Identifiable {
    public var id: String { file.path }
    /// The path below the folder it was found in, such as `CLAUDE.md` or `rules/swift.md`.
    public let name: String
    public let source: Source
    public let file: URL
    public let size: Int
    public let modified: Date
    /// What the file costs in every conversation; nil until the probe answers.
    public var tokens: Int?
  }

  /// A skill folder's `SKILL.md`, or a command file, which the CLI also lists as a skill.
  public struct Skill: Sendable, Equatable, Identifiable {
    public var id: String { file?.path ?? "built-in#\(name)" }
    /// A plugin's skills and commands are `<plugin>:<name>`, a personal command in a subfolder `<folder>:<name>`.
    public let name: String
    public let summary: String
    public let source: Source
    /// Nil for a skill built into the CLI.
    public let file: URL?
    public let isCommand: Bool
    public let uses: Int
    public let lastUsed: Date?
    public let modified: Date?
    /// Its description's cost in every conversation; nil until the probe answers, and after it for a skill Claude cannot load by itself.
    public var tokens: Int?
  }

  public struct Subagent: Sendable, Equatable, Identifiable {
    public var id: String { file?.path ?? "built-in#\(name)" }
    public let name: String
    public let summary: String
    public let model: String
    public let source: Source
    /// Nil for a subagent built into the CLI.
    public let file: URL?
    public let modified: Date?
  }

  public struct Plugin: Sendable, Equatable, Identifiable {
    /// `<name>@<marketplace>`, or `<name>@synced` for a claude.ai plugin, the keys settings and usage use.
    public let id: String
    public let name: String
    /// Nil for a claude.ai plugin.
    public let marketplace: String?
    public let version: String
    public let isEnabled: Bool
    public let folder: URL?
    /// Its `README.md`, else its `.claude-plugin/plugin.json`.
    public let file: URL?
    public let contents: Contents
    public let uses: Int
    public let lastUsed: Date?

    public struct Contents: Sendable, Equatable {
      public var skills = 0
      public var subagents = 0
      public var hooks = 0
      public var servers = 0
    }
  }

  public struct Server: Sendable, Equatable, Identifiable {
    public var id: String { "\(definedIn?.path ?? "claude.ai")#\(name)" }
    public let name: String
    public let source: Source
    public let kind: Kind
    public let command: String
    public let arguments: [String]
    public let address: String
    /// Names only: the values may be secrets and are never read.
    public let environmentKeys: [String]
    public let headerKeys: [String]
    /// Nil for a claude.ai connector, which only the probe knows.
    public let definedIn: URL?
    /// connected, failed, needs-auth, pending or disabled; the rest of these are nil until the probe answers.
    public var status: String?
    public var error: String?
    public var tools: [Tool]?
    /// Its instructions and the tools loaded up front.
    public var tokens: Int?
    /// The tools Claude searches for when it needs them.
    public var deferredTokens: Int?

    public enum Kind: Sendable, Equatable { case stdio, http, sse }

    public struct Tool: Sendable, Equatable {
      public let name: String
      public let summary: String
    }
  }

  public struct Hook: Sendable, Equatable, Identifiable {
    public let id: String
    public let event: String
    public let matcher: String
    /// The shell command, or the prompt of a prompt hook.
    public let command: String
    public let source: Source
    public let file: URL
  }

  public struct Permission: Sendable, Equatable, Identifiable {
    public var id: String { "\(file.path)#\(behavior)/\(rule)" }
    public let rule: String
    public let behavior: Behavior
    public let source: Source
    public let file: URL

    public enum Behavior: Sendable, Equatable { case allow, ask, deny, directory }
  }

  /// Reads every kind and runs Doctor's disk checks. `config` is the CLI's config folder, `state` its `.claude.json`, `managed` the
  /// folder of the Mac's managed `CLAUDE.md` and `managed-settings.json`, `agents` the `~/.agents` folder the `skills` CLI installs to.
  public static func read(config: URL, state: URL, managed: URL, agents: URL, now: Date = .now) -> UserScope {
    let stateJSON = jsonObject(at: state)
    let settings = config.appending(path: "settings.json")
    let managedSettings = managed.appending(path: "managed-settings.json")
    let settingsJSON = jsonObject(at: settings)
    let usage = Usage(state: stateJSON)
    var scope = UserScope()

    scope.instructions = instructions(config: config, managed: managed)
    scope.skills = personalSkills(in: config, usage: usage) + commands(in: config.appending(path: "commands"), plugin: nil, usage: usage) + claudeAISkills(in: config, usage: usage)
    scope.subagents = subagents(in: config.appending(path: "agents"), plugin: nil)
    scope.servers = servers(in: stateJSON["mcpServers"] as? [String: Any] ?? [:], source: .personal, definedIn: state)

    for (file, json, source) in [(settings, settingsJSON, Source.personal), (managedSettings, jsonObject(at: managedSettings), .managed)] {
      scope.hooks += hooks(in: json["hooks"] as? [String: Any] ?? [:], source: source, file: file)
      scope.permissions += permissions(in: json["permissions"] as? [String: Any] ?? [:], source: source, file: file)
    }

    for plugin in plugins(in: config, settings: settingsJSON, usage: usage) {
      let parts = parts(of: plugin, usage: usage)

      scope.plugins.append(plugin.with(parts.contents))
      guard plugin.isEnabled else { continue }

      scope.skills += parts.skills
      scope.subagents += parts.subagents
      scope.hooks += parts.hooks
      scope.servers += parts.servers
    }

    scope.skills.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    scope.subagents.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    scope.servers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    scope.plugins.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    scope.checks = diskChecks(scope, config: config, state: state, settings: settingsJSON, agents: agents, now: now) + probeChecks(Probe(), servers: [])
    return scope
  }

  private static func instructions(config: URL, managed: URL) -> [Instruction] {
    var files = [("CLAUDE.md", config.appending(path: "CLAUDE.md"), Source.personal)]
    let rules = config.appending(path: "rules")

    files += markdownFiles(under: rules).map { ("rules/\($0)", rules.appending(path: $0), .personal) }
    files.append(("CLAUDE.md", managed.appending(path: "CLAUDE.md"), .managed))

    return files.compactMap { name, file, source in
      guard FileManager.default.fileExists(atPath: file.path) else { return nil }

      let facts = fileFacts(file)
      return Instruction(name: name, source: source, file: file, size: facts.size, modified: facts.modified)
    }
  }

  static func subagents(in folder: URL, plugin: String?) -> [Subagent] {
    markdownFiles(under: folder).compactMap { path in
      let file = folder.appending(path: path)
      guard let text = text(of: file) else { return nil }

      let fields = frontmatter(of: text)
      let name = fields["name"].flatMap { $0.isEmpty ? nil : $0 } ?? URL(filePath: path).deletingPathExtension().lastPathComponent
      return Subagent(name: plugin.map { "\($0):\(name)" } ?? name, summary: fields["description"] ?? "", model: fields["model"] ?? "", source: plugin.map(Source.plugin) ?? .personal, file: file, modified: fileFacts(file).modified)
    }
  }
}

extension UserScope.Plugin {
  func with(_ contents: Contents) -> Self {
    Self(id: id, name: name, marketplace: marketplace, version: version, isEnabled: isEnabled, folder: folder, file: file, contents: contents, uses: uses, lastUsed: lastUsed)
  }
}

/// How often each skill and plugin ran and when last, from `skillUsage` and `pluginUsage` in `.claude.json`.
struct Usage {
  let skills: [String: (count: Int, last: Date?)]
  let plugins: [String: (count: Int, last: Date?)]

  init(state: [String: Any]) {
    func entries(_ key: String) -> [String: (count: Int, last: Date?)] {
      (state[key] as? [String: Any] ?? [:]).compactMapValues { value in
        guard let entry = value as? [String: Any] else { return nil }

        return (entry["usageCount"] as? Int ?? 0, (entry["lastUsedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) })
      }
    }

    skills = entries("skillUsage")
    plugins = entries("pluginUsage")
  }
}

// MARK: Disk

/// A JSON file's top-level object. A missing file is empty; one that cannot be read or parsed is logged and empty.
func jsonObject(at url: URL) -> [String: Any] {
  do {
    let data = try Data(contentsOf: url)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      log.error("\(url.path, privacy: .public) does not hold a JSON object")
      return [:]
    }

    return object
  } catch CocoaError.fileReadNoSuchFile {
    return [:]
  } catch {
    log.error("Could not read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    return [:]
  }
}

/// A text file's contents; nil, and logged unless missing, when it cannot be read.
func text(of url: URL) -> String? {
  do {
    return try String(contentsOf: url, encoding: .utf8)
  } catch CocoaError.fileReadNoSuchFile {
    return nil
  } catch {
    log.error("Could not read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    return nil
  }
}

/// The `.md` files in `folder` and the folders below it, as paths relative to it, skipping hidden files and folders.
func markdownFiles(under folder: URL) -> [String] {
  guard FileManager.default.fileExists(atPath: folder.path), let walk = FileManager.default.enumerator(atPath: folder.path) else { return [] }

  var paths: [String] = []

  while let path = walk.nextObject() as? String {
    if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }

    if path.hasSuffix(".md") { paths.append(path) }
  }

  return paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

func fileFacts(_ url: URL) -> (size: Int, modified: Date) {
  do {
    let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
    return (values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
  } catch {
    log.error("Could not read the size and date of \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    return (0, .distantPast)
  }
}
