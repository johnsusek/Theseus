import ClaudeEngine
import ClaudeWorkspace
import Foundation
import TheseusCore

/// A row of a config pane's table: what its columns show, the file it opens, and the text under the table.
struct ConfigRow: Equatable, Sendable {
  let id: String
  let name: String
  /// Where the item applies, a memory's type, or a server's status.
  let kind: String
  /// Nil for an item every project shares.
  let project: URL?
  let detail: String
  /// The last column: a version or a tool count, unless `date` fills it.
  var note = ""
  var date: Date?
  /// What a double-click opens, and what shows under the table unless `text` does.
  let file: URL?
  /// Shown under the table in place of the file, for an MCP server, whose file holds much else.
  var text: String?
  /// What the filter bar picks the row by: a memory's type or an MCP server's status as the CLI writes it.
  var category = ""
  /// The file or folder the item comes from, which the settings-file segments pick; nil for a memory or a permission rule.
  var scope: ClaudeConfig.Scope?
  /// A permission rule, which several settings files can set.
  var permission: ClaudeConfig.Permission?
  /// A plugin's or MCP server's switch, which the On column shows; nil for an item without one.
  var switchState: ClaudeConfig.SwitchState?
  /// The plugin or server the switch turns on and off.
  var plugin: ClaudeConfig.Plugin?
  var server: ClaudeConfig.Server?
  /// Another item of the name wins wherever this one applies, so the CLI never uses it.
  var isOverridden = false
  /// Which item wins, or the projects where a global item loses to their own.
  var overrideTip: String?

  /// Whether the item comes from `scope`'s file, or a permission rule is set there.
  func comes(from scope: ClaudeConfig.Scope) -> Bool { permission.map { $0.levels[scope] != nil } ?? (self.scope == scope) }

  /// Whether the row is an MCP server whose tools Claude finds by searching.
  var isDeferred: Bool { server?.isDeferred == true }

  var projectName: String { project?.lastPathComponent ?? String(localized: .projectsConfigAllProjects) }

  /// Whether Claude loads the item in the project at `path`: its own items and the ones every project shares. Every item when nil.
  func loads(in path: String?) -> Bool { path == nil || project == nil || project?.path == path }

  /// Every item of `section` at user scope and in `projects`, read from disk. `transcripts` is the CLI's folder of per-project
  /// folders, which hold the memories; `reports` is what running conversations report about their MCP servers, by project path.
  static func read(_ section: ProjectsSection, projects: [URL], transcripts: URL, reports: [String: [McpServerStatus]]) -> [ConfigRow] {
    let config = ClaudePaths.configDirectory
    let files = ClaudeConfig.settingsFiles(config: config, managed: ClaudePaths.managedDirectory, projects: projects)

    switch section {
    case .skills:
      let skills = ClaudeConfig.skills(config: config, projects: projects)
      return marked(skills.map(row), ClaudeConfig.overrides(ClaudeConfig.contenders(skills: skills)))
    case .agents:
      let agents = ClaudeConfig.agents(config: config, projects: projects)
      return marked(agents.map(row), ClaudeConfig.overrides(ClaudeConfig.contenders(agents: agents)))
    case .memories:
      return projects.flatMap { project in
        Memory.all(in: ClaudeConfig.memoryFolder(of: project, in: transcripts)).map { ConfigRow(id: $0.url.path, name: $0.name, kind: $0.typeTitle, project: project, detail: $0.summary, date: $0.modified, file: $0.url, category: $0.type) }
      }
    case .instructions:
      return ClaudeConfig.instructions(config: config, managed: ClaudePaths.managedDirectory, projects: projects).map { ConfigRow(id: $0.id, name: $0.name, kind: $0.scope.title, project: $0.project, detail: ($0.url.path as NSString).abbreviatingWithTildeInPath, date: $0.modified, file: $0.url, scope: $0.scope) }
    case .plugins:
      let plugins = ClaudeConfig.plugins(config: config, projects: projects)
      let states = ClaudeConfig.pluginStates(plugins, files: files)
      let rows = plugins.map { plugin in
        ConfigRow(id: plugin.id, name: plugin.name, kind: plugin.scope.title, project: plugin.project, detail: plugin.summary, note: plugin.version, file: plugin.file, scope: plugin.scope, switchState: states[plugin.id], plugin: plugin)
      }
      return marked(rows, ClaudeConfig.overrides(ClaudeConfig.contenders(plugins: plugins)))
    case .mcpServers:
      let servers = ClaudeConfig.servers(state: ClaudePaths.globalConfig, projects: projects)
      let states = ClaudeConfig.serverStates(servers, state: ClaudePaths.globalConfig, files: files, projects: projects)
      let rows = servers.map { server in
        let status = server.status(in: reports)
        var text = server.definition

        if let tools = status?.tools, !tools.isEmpty { text += "\n\n" + String(localized: .projectsConfigTools(names: tools.map(\.name).formatted(.list(type: .and)))) }

        if let error = status?.error { text += "\n\n" + error }

        return ConfigRow(id: server.id, name: server.name, kind: status.map { statusTitle($0.status) } ?? "", project: server.project, detail: server.launch, note: status.map { ($0.tools?.count ?? 0).formatted() } ?? "", file: server.file, text: text, category: status?.status ?? "", scope: server.scope, switchState: states[server.id], server: server)
      }
      return marked(rows, ClaudeConfig.overrides(ClaudeConfig.contenders(servers: servers)))
    case .hooks:
      return ClaudeConfig.hooks(in: files).map { ConfigRow(id: $0.id, name: $0.event, kind: section.scopeTitle($0.scope), project: $0.project, detail: $0.command, note: $0.matcher, file: $0.file, text: $0.definition, scope: $0.scope) }
    case .permissions:
      return ClaudeConfig.permissions(in: files).map { rule in
        // Where each entry lives, from the file that ranks highest.
        let entries = [ClaudeConfig.Scope.managed, .local, .project, .user].compactMap { scope -> String? in
          guard let behavior = rule.levels[scope], let file = rule.files[scope] else { return nil }

          return String(localized: .projectsPermissionsEntry(behavior: behavior.title, file: (file.path as NSString).abbreviatingWithTildeInPath))
        }

        return ConfigRow(id: rule.id, name: rule.rule, kind: rule.resolved?.title ?? "", project: rule.project, detail: rule.sources.map(section.scopeTitle).formatted(.list(type: .and)), file: rule.sources.first.flatMap { rule.files[$0] }, text: entries.joined(separator: "\n"), category: rule.resolved?.key ?? "", permission: rule)
      }
    default:
      return []
    }
  }

  /// A skill or an agent.
  private static func row(_ file: ClaudeConfig.File) -> ConfigRow {
    ConfigRow(id: file.id, name: file.name, kind: file.scope.title, project: file.project, detail: file.summary, date: file.modified, file: file.url, scope: file.scope)
  }

  /// Fades the rows another of their name overrides everywhere, naming the winner's scope and project in the tip; a global row that
  /// loses only in some projects keeps its look and names them.
  private static func marked(_ rows: [ConfigRow], _ overrides: [String: ClaudeConfig.Override]) -> [ConfigRow] {
    let byId = Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }

    return rows.map { row in
      var marked = row

      switch overrides[row.id] {
      case .everywhere(let winner)?:
        let winning = byId[winner]
        marked.isOverridden = true
        marked.overrideTip = String(localized: .projectsConfigOverriddenBy(scope: winning?.scope?.title ?? "", project: winning?.projectName ?? ""))
      case .inProjects(let projects)?:
        marked.overrideTip = String(localized: .projectsConfigOverriddenIn(projects: projects.map(\.lastPathComponent).formatted(.list(type: .and))))
      case nil:
        break
      }

      return marked
    }
  }

  /// The MCP server statuses the CLI reports, in the order the filter offers them.
  static let statuses = ["connected", "failed", "needs-auth", "pending", "disabled"]

  /// connected, failed, needs-auth, pending or disabled; any other status shows as the CLI wrote it.
  static func statusTitle(_ status: String) -> String {
    switch status {
    case "connected": String(localized: .projectsConfigStatusConnected)
    case "failed": String(localized: .projectsConfigStatusFailed)
    case "needs-auth": String(localized: .projectsConfigStatusNeedsAuth)
    case "pending": String(localized: .projectsConfigStatusPending)
    case "disabled": String(localized: .projectsConfigStatusDisabled)
    default: status
    }
  }

  /// The symbol the status column and the filter draw for a status.
  static func statusSymbol(_ status: String) -> String? {
    switch status {
    case "connected": "checkmark"
    case "failed": "xmark"
    case "needs-auth": "key"
    case "pending": "clock"
    case "disabled": "minus"
    default: nil
    }
  }
}

extension ClaudeConfig.Behavior {
  var title: String {
    switch self {
    case .allow: String(localized: .projectsPermissionsAllow)
    case .ask: String(localized: .projectsPermissionsAsk)
    case .deny: String(localized: .projectsPermissionsDeny)
    }
  }

  var symbol: String {
    switch self {
    case .allow: "checkmark.circle"
    case .ask: "questionmark.circle"
    case .deny: "nosign"
    }
  }
}

extension ClaudeConfig.Scope {
  var title: String {
    switch self {
    case .user: String(localized: .projectsConfigScopeUser)
    case .claudeAI: String(localized: .projectsConfigScopeClaudeAI)
    case .managed: String(localized: .projectsConfigScopeManaged)
    case .project: String(localized: .projectsConfigScopeProject)
    case .local: String(localized: .projectsConfigScopeLocal)
    }
  }
}
