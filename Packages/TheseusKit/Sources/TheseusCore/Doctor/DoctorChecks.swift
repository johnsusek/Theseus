import ClaudeWorkspace
import Foundation

/// Doctor's checks: quick reads of Claude's files on disk, for the user's own setup and for each project. None starts the CLI or uses the
/// network.
public enum DoctorChecks {
  /// Every problem in the CLI's folder `config`, its `globalConfig` file and `projects`: errors first, the user's own before each
  /// project's. `home` is where commands and `~` imports resolve.
  public static func all(home: URL, config: URL, globalConfig: URL, projects: [URL], claude: ClaudeLookup, now: Date) -> [DoctorProblem] {
    var examination = Examination(home: home.standardizedFileURL, config: config.standardizedFileURL, stateFile: globalConfig.standardizedFileURL, claude: claude, now: now)
    examination.checkUser()

    for project in projects { examination.checkProject(project.standardizedFileURL) }

    let kinds = DoctorProblem.Kind.allCases
    let key = { (problem: DoctorProblem) in (problem.kind.isError ? 0 : 1, problem.project?.lastPathComponent.lowercased() ?? "", problem.project?.path ?? "", kinds.firstIndex(of: problem.kind) ?? 0, problem.item.lowercased()) }
    return examination.problems.sorted { key($0) < key($1) }
  }
}

/// A skill or command file and the name the CLI calls it by.
private struct Invocable {
  let name: String
  let file: URL
  let text: String
  let isCommand: Bool
}

/// One run of the checks, gathering problems as it reads.
private struct Examination {
  let home: URL
  let config: URL
  /// `~/.claude.json`, which holds user and local MCP servers and skill usage.
  let stateFile: URL
  let searchPath: String?
  let now: Date
  var problems: [DoctorProblem] = []
  /// What `stateFile` holds.
  var state: [String: Any] = [:]
  /// Nil when the plugin list is missing or broken, so enabled plugins go unchecked.
  var installed: Set<String>?
  var personal: [Invocable] = []

  init(home: URL, config: URL, stateFile: URL, claude: ClaudeLookup, now: Date) {
    self.home = home
    self.config = config
    self.stateFile = stateFile
    self.now = now

    switch claude {
    case .found(let searchPath):
      self.searchPath = searchPath
      let installs = DoctorChecks.executables(named: "claude", on: searchPath)
      guard installs.count > 1 else { break }

      // The first runs; an install's own updater keeps writing to its copy, so the one that runs can fall behind unseen.
      let lines = installs.map { file in
        let target = file.resolvingSymlinksInPath()
        return target.path == file.path ? name(of: file, in: nil) : "\(name(of: file, in: nil)) -> \(name(of: target, in: nil))"
      }
      problems.append(DoctorProblem(.claudeDuplicate, .installation, item: name(of: installs[0], in: nil), file: installs[0], text: lines.joined(separator: "\n")))
    case .missing(let searchPath):
      self.searchPath = searchPath
      problems.append(DoctorProblem(.claudeMissing, .installation, item: "claude", text: searchPath.split(separator: ":").joined(separator: "\n")))
    case .unknown: self.searchPath = nil
    }
  }

  mutating func add(_ kind: DoctorProblem.Kind, _ area: DoctorProblem.Area, item: String, project: URL?, file: URL? = nil, reason: DoctorProblem.Reason? = nil, text: String? = nil) {
    problems.append(DoctorProblem(kind, area, item: item, project: project, file: file, reason: reason, text: text))
  }

  /// How the table names `file`: below the project, or below the home folder with `~`.
  func name(of file: URL, in project: URL?) -> String {
    let path = file.standardizedFileURL.path

    if let project, path.hasPrefix(project.path + "/") { return String(path.dropFirst(project.path.count + 1)) }

    return path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
  }

  /// The object in `file`, or nil when it is missing or broken, which adds a `kind` problem showing the file unless `showsText` is false.
  @discardableResult
  mutating func read(_ file: URL, _ kind: DoctorProblem.Kind, _ area: DoctorProblem.Area, project: URL?, lenient: Bool = false, showsText: Bool = true) -> [String: Any]? {
    switch DoctorChecks.parse(file, lenient: lenient) {
    case .missing: return nil
    case .object(let object): return object
    case .failed(let reason, let text):
      add(kind, area, item: name(of: file, in: project), project: project, file: file, reason: reason, text: showsText ? text : nil)
      return nil
    }
  }

  // MARK: User

  mutating func checkUser() {
    // It runs to megabytes and holds account details, so the detail shows only the parser's message.
    state = read(stateFile, .stateUnreadable, .settings, project: nil, showsText: false) ?? [:]

    let pluginList = config.appending(path: "plugins/installed_plugins.json")

    if let list = read(pluginList, .pluginListUnreadable, .plugins, project: nil) { checkInstalled(list, file: pluginList) }

    read(config.appending(path: "plugins/known_marketplaces.json"), .pluginListUnreadable, .plugins, project: nil)

    let settingsFile = config.appending(path: "settings.json")

    if let settings = read(settingsFile, .settingsUnreadable, .settings, project: nil) { checkEnabledPlugins(settings, file: settingsFile, project: nil) }

    checkServers(state["mcpServers"], file: stateFile, project: nil, directory: home)
    checkSignIns()
    personal = invocables(in: config)
    checkFolder(config, invocables: personal, project: nil)
    checkSharedNames(personal, project: nil)
    checkUnused()
    checkImports(config.appending(path: "CLAUDE.md"), project: nil)
  }

  /// Plugins installed into folders that are gone, and the names of every installed plugin for `checkEnabledPlugins`.
  mutating func checkInstalled(_ list: [String: Any], file: URL) {
    let plugins = list["plugins"] as? [String: Any] ?? [:]
    installed = Set(plugins.keys)

    for (key, value) in plugins.sorted(by: { $0.key < $1.key }) {
      let installs = value as? [[String: Any]] ?? []

      for install in installs {
        guard let path = install["installPath"] as? String, !DoctorChecks.exists(URL(filePath: path)) else { continue }

        let project = (install["projectPath"] as? String).map { URL(filePath: $0, directoryHint: .isDirectory).standardizedFileURL }
        add(.pluginMissing, .plugins, item: key, project: project, file: file, reason: .text(path))
      }
    }
  }

  mutating func checkEnabledPlugins(_ settings: [String: Any], file: URL, project: URL?) {
    guard let installed, let enabled = settings["enabledPlugins"] as? [String: Any] else { return }

    for (key, value) in enabled.sorted(by: { $0.key < $1.key }) where value as? Bool == true && !installed.contains(key) {
      add(.pluginNotInstalled, .plugins, item: key, project: project, file: file)
    }
  }

  /// Adds a problem for each stdio server in `entries` whose command is not found. `skipping` names servers turned off.
  mutating func checkServers(_ entries: Any?, file: URL, project: URL?, directory: URL, skipping: Set<String> = []) {
    guard let servers = entries as? [String: Any] else { return }

    for (name, value) in servers.sorted(by: { $0.key < $1.key }) where !skipping.contains(name) {
      guard let server = value as? [String: Any], let command = server["command"] as? String, (server["type"] as? String ?? "stdio") == "stdio" else { continue }

      guard !DoctorChecks.finds(command, from: directory, home: home, searchPath: searchPath) else { continue }

      add(.serverCommandMissing, .mcpServers, item: name, project: project, file: file, reason: .text(command), text: DoctorChecks.describe(server))
    }
  }

  /// The servers the CLI noted as needing sign-in in the past week. It keeps the note for every project, so the problem has none.
  mutating func checkSignIns() {
    guard case .object(let waiting) = DoctorChecks.parse(config.appending(path: "mcp-needs-auth-cache.json")) else { return }

    let since = now.addingTimeInterval(-7 * 86400).timeIntervalSince1970 * 1000

    for (name, entry) in waiting.sorted(by: { $0.key < $1.key }) {
      guard let stamp = (entry as? [String: Any])?["timestamp"] as? Double, stamp >= since else { continue }

      add(.serverNeedsSignIn, .mcpServers, item: name, project: nil)
    }
  }

  /// Personal skills that have not run in 90 days and have not changed in that time either, so a new skill is not one.
  mutating func checkUnused() {
    let usage = state["skillUsage"] as? [String: Any] ?? [:]
    let stale = now.addingTimeInterval(-90 * 86400)

    for skill in personal where !skill.isCommand {
      let used = ((usage[skill.name] as? [String: Any])?["lastUsedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
      guard max(used ?? .distantPast, DoctorChecks.modified(skill.file) ?? .distantPast) < stale else { continue }

      add(.skillUnused, .skills, item: skill.name, project: nil, file: skill.file, text: skill.text)
    }
  }

  // MARK: Project

  mutating func checkProject(_ project: URL) {
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: project.path, isDirectory: &isFolder), isFolder.boolValue else { return }

    let local = (state["projects"] as? [String: Any])?[project.path] as? [String: Any] ?? [:]
    var disabled = Set(local["disabledMcpjsonServers"] as? [String] ?? [])

    let claude = project.appending(path: ".claude", directoryHint: .isDirectory)

    // A project whose .claude folder is the CLI's own, as at the home folder, had it checked with the user's setup.
    if claude.path != config.path {
      for file in [claude.appending(path: "settings.json"), claude.appending(path: "settings.local.json")] {
        guard let settings = read(file, .settingsUnreadable, .settings, project: project) else { continue }

        checkEnabledPlugins(settings, file: file, project: project)
        disabled.formUnion(settings["disabledMcpjsonServers"] as? [String] ?? [])
      }

      let launchFile = claude.appending(path: "launch.json")

      if let launch = read(launchFile, .launchUnreadable, .servers, project: project, lenient: true) { checkLaunch(launch, file: launchFile, project: project) }

      let own = invocables(in: claude)
      checkFolder(claude, invocables: own, project: project)
      checkSharedNames(own, project: project)
      checkImports(claude.appending(path: "CLAUDE.md"), project: project)
    }

    let mcpFile = project.appending(path: ".mcp.json")

    if let mcp = read(mcpFile, .mcpConfigUnreadable, .mcpServers, project: project) { checkServers(mcp["mcpServers"], file: mcpFile, project: project, directory: project, skipping: disabled) }

    checkServers(local["mcpServers"], file: stateFile, project: project, directory: project)

    for name in ["CLAUDE.md", "CLAUDE.local.md"] { checkImports(project.appending(path: name), project: project) }

    checkMemory(of: project)
  }

  mutating func checkLaunch(_ launch: [String: Any], file: URL, project: URL) {
    for configuration in launch["configurations"] as? [[String: Any]] ?? [] {
      var executable = configuration["runtimeExecutable"] as? String

      if executable == nil, configuration["program"] != nil { executable = "node" }

      guard let executable, let name = configuration["name"] as? String else { continue }

      let directory = LaunchFiles.directory(configuration["cwd"] as? String, in: project)
      guard !DoctorChecks.finds(executable, from: directory, home: home, searchPath: searchPath) else { continue }

      add(.launchCommandMissing, .servers, item: name, project: project, file: file, reason: .text(executable), text: DoctorChecks.describe(configuration))
    }
  }

  /// Each memory the project's MEMORY.md links to that is not in the memory folder.
  mutating func checkMemory(of project: URL) {
    let folder = ClaudeConfig.memoryFolder(of: project, in: config.appending(path: "projects"))
    let index = folder.appending(path: "MEMORY.md")
    guard let text = DoctorChecks.text(of: index) else { return }

    for target in DoctorChecks.memoryLinks(in: text) where !DoctorChecks.exists(folder.appending(path: target)) {
      add(.memoryLinkMissing, .memories, item: target, project: project, file: index, text: text)
    }
  }

  // MARK: Shared

  /// Broken links, skill folders with no SKILL.md, frontmatter that never closes and agents missing a name or description, in a
  /// `.claude` folder. `invocables` are the folder's skills and commands.
  mutating func checkFolder(_ claude: URL, invocables: [Invocable], project: URL?) {
    let folders: [(String, Bool, DoctorProblem.Area)] = [("skills", false, .skills), ("commands", true, .skills), ("agents", true, .agents)]

    for (folder, deep, area) in folders {
      for (link, target) in DoctorChecks.deadLinks(in: claude.appending(path: folder), deep: deep) {
        add(.brokenLink, area, item: name(of: link, in: project), project: project, file: link, reason: .text(target), text: "\(name(of: link, in: project)) -> \(target)")
      }
    }

    // A folder holding a plugin, as a mod's does, is no skill.
    let skillFolders = DoctorChecks.visibleFolders(in: claude.appending(path: "skills")).filter { folder in
      folder.lastPathComponent != "synced" && !DoctorChecks.exists(folder.appending(path: ".claude-plugin"))
    }

    for folder in skillFolders where !DoctorChecks.exists(folder.appending(path: "SKILL.md")) {
      let listing = DoctorChecks.names(in: folder).filter { !$0.hasPrefix(".") }.map { "  " + $0 }
      add(.skillFileMissing, .skills, item: name(of: folder, in: project), project: project, file: folder, text: ([name(of: folder, in: project) + "/"] + listing).joined(separator: "\n"))
    }

    for skill in invocables where DoctorChecks.isUnclosed(skill.text) {
      add(.frontmatterUnclosed, .skills, item: name(of: skill.file, in: project), project: project, file: skill.file, text: skill.text)
    }

    let agents = claude.appending(path: "agents")

    for path in DoctorChecks.markdownFiles(under: agents) {
      let file = agents.appending(path: path)
      guard let text = DoctorChecks.text(of: file) else { continue }

      if DoctorChecks.isUnclosed(text) {
        add(.frontmatterUnclosed, .agents, item: name(of: file, in: project), project: project, file: file, text: text)
        continue
      }

      let fields = frontmatter(of: text)
      guard fields["name", default: ""].isEmpty || fields["description", default: ""].isEmpty else { continue }

      add(.agentIncomplete, .agents, item: name(of: file, in: project), project: project, file: file, text: text)
    }
  }

  /// The skills and commands in a `.claude` folder by the names the CLI gives them: a skill's frontmatter name or its folder's, and a
  /// command's path below `commands` with `:` between folders.
  func invocables(in claude: URL) -> [Invocable] {
    let skills = DoctorChecks.visibleFolders(in: claude.appending(path: "skills")).filter { $0.lastPathComponent != "synced" }.compactMap { folder -> Invocable? in
      let file = folder.appending(path: "SKILL.md")
      guard let text = DoctorChecks.text(of: file) else { return nil }

      let named = frontmatter(of: text)["name", default: ""]
      return Invocable(name: named.isEmpty ? folder.lastPathComponent : named, file: file, text: text, isCommand: false)
    }

    let commands = claude.appending(path: "commands")

    return skills + DoctorChecks.markdownFiles(under: commands).compactMap { path in
      let file = commands.appending(path: path)
      return DoctorChecks.text(of: file).map { Invocable(name: String(path.dropLast(3)).replacing("/", with: ":"), file: file, text: $0, isCommand: true) }
    }
  }

  /// Names that more than one skill or command answers to, of which only one runs. A project's are checked against the user's too, since
  /// a personal skill wins over a project's.
  mutating func checkSharedNames(_ invocables: [Invocable], project: URL?) {
    let others = project == nil ? [] : personal
    let byName = Dictionary(grouping: invocables + others, by: \.name)

    for (name, sharing) in byName.sorted(by: { $0.key < $1.key }) where sharing.count > 1 && invocables.contains(where: { $0.name == name }) {
      let files = sharing.map(\.file)
      add(.sharedName, .skills, item: name, project: project, file: invocables.first { $0.name == name }?.file, text: files.map { self.name(of: $0, in: nil) }.joined(separator: "\n"))
    }
  }

  /// Each `@` import in an instructions file that names a file that is not there.
  mutating func checkImports(_ file: URL, project: URL?) {
    guard let text = DoctorChecks.text(of: file) else { return }

    for path in DoctorChecks.imports(in: text) where !DoctorChecks.exists(DoctorChecks.resolve(path, from: file.deletingLastPathComponent(), home: home)) {
      add(.importMissing, .instructions, item: name(of: file, in: project), project: project, file: file, reason: .text("@" + path), text: text)
    }
  }
}
