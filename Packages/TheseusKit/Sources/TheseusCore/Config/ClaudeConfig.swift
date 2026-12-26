import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// What Claude loads besides memories, read from disk: instruction files, skills, plugins and MCP servers, at user scope and in each
/// project asked about. A missing file or folder reads as nothing; one that cannot be read or parsed is logged and left out.
public enum ClaudeConfig {
  /// The CLI keeps a project's memory beside its transcripts in `projects`, in a folder named for the project's path with every other
  /// character a dash.
  public static func memoryFolder(of project: URL, in projects: URL) -> URL {
    let slug = String(project.standardizedFileURL.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    return projects.appending(path: "\(slug)/memory", directoryHint: .isDirectory)
  }

  /// Where an item applies. Project and local items belong to one project; local ones stay out of its repository. The cases run in the
  /// order settings files rank, lowest first.
  public enum Scope: String, Sendable, Hashable, CaseIterable {
    case user, claudeAI, project, local, managed
  }

  /// An instruction file or a skill.
  public struct File: Sendable, Equatable, Identifiable {
    /// The file's path.
    public var id: String { url.path }
    /// A skill's name, or an instruction file's path below the folder it was found in, such as `.claude/rules/swift.md`.
    public let name: String
    public let scope: Scope
    /// Nil at user, claude.ai and managed scope.
    public let project: URL?
    public let url: URL
    /// A skill's description; empty for an instruction file.
    public let summary: String
    /// When the file last changed.
    public let modified: Date
  }

  /// An installed plugin, from `installed_plugins.json` or a claude.ai account's synced manifest.
  public struct Plugin: Sendable, Equatable, Identifiable {
    /// The plugin's name, marketplace, scope and project together, since one plugin can be installed at several scopes.
    public var id: String { "\(name)@\(marketplace)#\(scope.rawValue)#\(project?.path ?? "")" }
    public let name: String
    /// Empty for a claude.ai plugin.
    public let marketplace: String
    public let scope: Scope
    /// The project a project or local plugin is installed in; nil otherwise.
    public let project: URL?
    /// The installed version; empty when the listing gives none.
    public let version: String
    /// The plugin's description.
    public let summary: String
    /// Its README.md, else its `.claude-plugin/plugin.json`; nil when it has neither.
    public let file: URL?
  }

  /// An MCP server defined in `.claude.json` or a project's `.mcp.json`.
  public struct Server: Sendable, Equatable, Identifiable {
    /// The defining file, project and name together.
    public var id: String { "\(file.path)#\(project?.path ?? "")#\(name)" }
    public let name: String
    public let scope: Scope
    /// The project a project or local server belongs to; nil for a user one.
    public let project: URL?
    /// `.claude.json` for a user or local server, the project's `.mcp.json` for a project one.
    public let file: URL
    /// The command and its arguments, or the address of a remote server.
    public let launch: String
    /// The definition as JSON with every environment and header value hidden, since those hold keys and tokens.
    public let definition: String
    /// Whether Claude finds the server's tools by searching instead of having them from the start, which `alwaysLoad` in the definition
    /// turns off.
    public var isDeferred = true

    /// What a running conversation reports about the server, from `reports` keyed by project path: one in its project for a project
    /// or local server, any for a user one.
    public func status(in reports: [String: [McpServerStatus]]) -> McpServerStatus? {
      if let project { return reports[project.path]?.first { $0.name == name } }

      return reports.values.joined().first { $0.name == name && ($0.scope == nil || $0.scope == "user") }
    }
  }

  /// Stands for an environment or header value in a server's definition.
  public static let hidden = "••••••••"

  // MARK: Instructions

  /// The instruction files that exist at user and managed scope and in each of `projects`. `config` is the CLI's config folder and `managed` the folder of the Mac's managed CLAUDE.md. A project's AGENTS.md lists beside
  /// its CLAUDE.md, though the CLI by default reads it only where the project has no CLAUDE.md.
  public static func instructions(config: URL, managed: URL, projects: [URL]) -> [File] {
    var files = existing(["CLAUDE.md"] + markdownPaths(in: config, below: "rules"), in: config, scope: .user, project: nil)
    files += existing(["CLAUDE.md"], in: managed, scope: .managed, project: nil)

    for project in projects {
      let paths = ["CLAUDE.md", "AGENTS.md", ".claude/CLAUDE.md", ".claude/AGENTS.md"] + markdownPaths(in: project, below: ".claude/rules")
      files += existing(paths, in: project, scope: .project, project: project)
      files += existing(["CLAUDE.local.md"], in: project, scope: .local, project: project)
    }

    return files
  }

  /// The files at `paths` below `folder` that exist, named by those paths.
  private static func existing(_ paths: [String], in folder: URL, scope: Scope, project: URL?) -> [File] {
    paths.compactMap { path in
      let url = folder.appending(path: path)
      guard let modified = modified(url) else { return nil }

      return File(name: path, scope: scope, project: project, url: url, summary: "", modified: modified)
    }
  }

  // MARK: Skills

  /// Skill folders and command files at user scope and in each project, which the CLI lists alike as skills, and the skills claude.ai
  /// syncs.
  public static func skills(config: URL, projects: [URL]) -> [File] {
    var found = skills(in: config, scope: .user, project: nil) + syncedSkills(in: config)

    for project in projects { found += skills(in: project.appending(path: ".claude"), scope: .project, project: project) }

    return found
  }

  /// `skills/<name>/SKILL.md` and `commands/**/*.md` in a `.claude` folder. A command in a subfolder is named `<folder>:<name>`.
  private static func skills(in folder: URL, scope: Scope, project: URL?) -> [File] {
    let skills = visibleFolders(in: folder.appending(path: "skills")).filter { $0.lastPathComponent != "synced" }.compactMap { skill in
      skillFile(skill.appending(path: "SKILL.md"), name: skill.lastPathComponent, scope: scope, project: project)
    }
    let commands = markdownPaths(in: folder, below: "commands").compactMap { path in
      skillFile(folder.appending(path: path), name: String(path.dropFirst("commands/".count).dropLast(3)).replacingOccurrences(of: "/", with: ":"), scope: scope, project: project)
    }

    return skills + commands
  }

  /// The skills each claude.ai account's manifest lists, each in a folder named for it beside the manifest.
  private static func syncedSkills(in config: URL) -> [File] {
    visibleFolders(in: config.appending(path: "skills/synced")).flatMap { account in
      let entries = jsonObject(at: account.appending(path: "manifest.json"))["skills"] as? [[String: Any]] ?? []

      return entries.compactMap { entry -> File? in
        guard let name = entry["name"] as? String else { return nil }

        return skillFile(account.appending(path: "\(name)/SKILL.md"), name: name, scope: .claudeAI, project: nil)
      }
    }
  }

  private static func skillFile(_ url: URL, name: String, scope: Scope, project: URL?) -> File? {
    guard let text = text(of: url), let modified = modified(url) else { return nil }

    return File(name: name, scope: scope, project: project, url: url, summary: frontmatter(of: text)["description"] ?? "", modified: modified)
  }

  // MARK: Agents

  /// `agents/**/*.md` at user scope and in each project's `.claude` folder, named by the frontmatter's `name`, else the file name.
  public static func agents(config: URL, projects: [URL]) -> [File] {
    var found = agents(in: config, scope: .user, project: nil)

    for project in projects { found += agents(in: project.appending(path: ".claude"), scope: .project, project: project) }

    return found
  }

  private static func agents(in folder: URL, scope: Scope, project: URL?) -> [File] {
    markdownPaths(in: folder, below: "agents").compactMap { path in
      let url = folder.appending(path: path)
      guard let text = text(of: url), let modified = modified(url) else { return nil }

      let fields = frontmatter(of: text)
      return File(name: fields["name"] ?? url.deletingPathExtension().lastPathComponent, scope: scope, project: project, url: url, summary: fields["description"] ?? "", modified: modified)
    }
  }

  // MARK: Plugins

  /// The plugins `installed_plugins.json` lists, user and managed ones and the project and local ones of the projects asked about, and
  /// the ones claude.ai syncs.
  public static func plugins(config: URL, projects: [URL]) -> [Plugin] {
    let installed = jsonObject(at: config.appending(path: "plugins/installed_plugins.json"))["plugins"] as? [String: Any] ?? [:]
    let paths = Dictionary(projects.map { ($0.standardizedFileURL.path, $0) }) { first, _ in first }
    var plugins: [Plugin] = []

    for (key, value) in installed {
      let parts = key.split(separator: "@", maxSplits: 1).map(String.init)

      for entry in value as? [[String: Any]] ?? [] {
        let scope: Scope? = switch entry["scope"] as? String {
        case "user": .user
        case "managed": .managed
        case "project": .project
        case "local": .local
        default: nil
        }
        let project = (entry["projectPath"] as? String).flatMap { paths[URL(filePath: $0).standardizedFileURL.path] }
        guard let scope, scope == .user || scope == .managed || project != nil else { continue }

        let folder = (entry["installPath"] as? String).map { URL(filePath: $0, directoryHint: .isDirectory) }
        plugins.append(plugin(parts.first ?? key, marketplace: parts.dropFirst().first ?? "", scope: scope, project: project, version: entry["version"] as? String ?? "", folder: folder, summary: nil))
      }
    }

    for account in visibleFolders(in: config.appending(path: "plugins/synced")) {
      let entries = jsonObject(at: account.appending(path: "manifest.json"))["plugins"] as? [[String: Any]] ?? []
      let folders = visibleFolders(in: account)

      for entry in entries {
        guard let name = entry["name"] as? String else { continue }

        let folder = folders.last { $0.lastPathComponent == name || $0.lastPathComponent.hasPrefix("\(name)~") }
        plugins.append(plugin(name, marketplace: "", scope: .claudeAI, project: nil, version: entry["version"] as? String ?? "", folder: folder, summary: entry["description"] as? String))
      }
    }

    return plugins
  }

  /// Takes the description from the plugin's manifest unless `summary` gives it.
  private static func plugin(_ name: String, marketplace: String, scope: Scope, project: URL?, version: String, folder: URL?, summary: String?) -> Plugin {
    let manifest = folder?.appending(path: ".claude-plugin/plugin.json")
    let readme = folder?.appending(path: "README.md")
    let file = [readme, manifest].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    let description = summary ?? manifest.map { jsonObject(at: $0)["description"] as? String ?? "" } ?? ""
    return Plugin(name: name, marketplace: marketplace, scope: scope, project: project, version: version, summary: description, file: file)
  }

  // MARK: MCP servers

  /// Servers from `.claude.json` at `state`, at user scope and for each project, and from each project's `.mcp.json`.
  public static func servers(state: URL, projects: [URL]) -> [Server] {
    let json = jsonObject(at: state)
    let local = json["projects"] as? [String: Any] ?? [:]
    var found = servers(in: json["mcpServers"], scope: .user, project: nil, file: state)

    for project in projects {
      let shared = project.appending(path: ".mcp.json")
      found += servers(in: (local[project.standardizedFileURL.path] as? [String: Any])?["mcpServers"], scope: .local, project: project, file: state)
      found += servers(in: jsonObject(at: shared)["mcpServers"], scope: .project, project: project, file: shared)
    }

    return found
  }

  /// `{"<name>": {type, command, args, env} or {type, url, headers}}`.
  private static func servers(in json: Any?, scope: Scope, project: URL?, file: URL) -> [Server] {
    (json as? [String: Any] ?? [:]).compactMap { name, value in
      guard var entry = value as? [String: Any] else { return nil }

      for key in ["env", "headers"] { entry[key] = (entry[key] as? [String: Any])?.mapValues { _ in hidden } }

      let command = ([entry["command"] as? String ?? ""] + (entry["args"] as? [String] ?? [])).filter { !$0.isEmpty }.joined(separator: " ")
      return Server(name: name, scope: scope, project: project, file: file, launch: entry["url"] as? String ?? command, definition: prettyJSON(entry), isDeferred: entry["alwaysLoad"] as? Bool != true)
    }
  }

  static func prettyJSON(_ object: [String: Any]) -> String {
    do {
      let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
      return String(decoding: data, as: UTF8.self)
    } catch {
      log.error("Could not write a server's definition as JSON: \(error.localizedDescription, privacy: .public)")
      return ""
    }
  }

  // MARK: Disk

  /// A JSON file's top-level object. A missing file is empty; one that cannot be read or parsed is logged and empty.
  static func jsonObject(at url: URL) -> [String: Any] {
    do {
      guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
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
  private static func text(of url: URL) -> String? {
    do {
      return try String(contentsOf: url, encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      log.error("Could not read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// When the file last changed; nil, and logged unless missing, when it cannot be read.
  private static func modified(_ url: URL) -> Date? {
    do {
      return try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      log.error("Could not read the date of \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// The `.md` files in `subfolder` of `folder` and the folders below it, as paths from `folder`, skipping hidden files and folders.
  private static func markdownPaths(in folder: URL, below subfolder: String) -> [String] {
    let root = folder.appending(path: subfolder)
    guard FileManager.default.fileExists(atPath: root.path), let walk = FileManager.default.enumerator(atPath: root.path) else { return [] }

    var paths: [String] = []

    while let path = walk.nextObject() as? String {
      if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }

      if path.hasSuffix(".md") { paths.append("\(subfolder)/\(path)") }
    }

    return paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  /// The visible folders in `folder`, following symlinks; a link with no target is left out.
  private static func visibleFolders(in folder: URL) -> [URL] {
    let names: [String]

    do {
      names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Could not list \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }

    return names.filter { !$0.hasPrefix(".") }.sorted().map { folder.appending(path: $0) }.filter { url in
      var isFolder: ObjCBool = false
      return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }
  }
}
