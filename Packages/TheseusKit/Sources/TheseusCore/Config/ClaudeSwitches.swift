import ClaudeWorkspace
import Foundation

/// Whether the CLI loads a plugin or connects to an MCP server, read from the settings files and `.claude.json` the way the CLI resolves
/// them, and written only to files that stay on this Mac: the user's settings, a project's local settings and `.claude.json`.
extension ClaudeConfig {
  /// A user-scope MCP server is on in some projects and off in others.
  public enum Switch: Sendable, Equatable {
    case on, off, mixed
  }

  /// A switch, and whether a file the app does not write decides it, so its checkbox cannot change it.
  public struct SwitchState: Sendable, Equatable {
    /// Whether the item is on, off or mixed across projects.
    public let value: Switch
    /// Whether a file the app does not write decides the value.
    public let isLocked: Bool
  }

  // MARK: Plugins

  /// The key in `enabledPlugins`: `<name>@<marketplace>`, or `<name>@synced` for a plugin claude.ai syncs.
  public static func pluginKey(_ plugin: Plugin) -> String { "\(plugin.name)@\(plugin.scope == .claudeAI ? "synced" : plugin.marketplace)" }

  /// Each plugin's switch, by id, from the highest of `files` whose `enabledPlugins` names it: the managed files, the last first, then
  /// the plugin's project's local and shared file, then the user's. A plugin none names is off, but for a claude.ai or managed one,
  /// which is on. A managed plugin, or one a managed file names, is locked.
  public static func pluginStates(_ plugins: [Plugin], files: [SettingsFile]) -> [String: SwitchState] {
    let entries = Dictionary(files.map { ($0.url, $0.contents["enabledPlugins"] as? [String: Any] ?? [:]) }) { first, _ in first }
    let managed = files.filter { $0.scope == .managed }.reversed()
    let user = files.filter { $0.scope == .user }
    var states: [String: SwitchState] = [:]

    for plugin in plugins {
      let own = [Scope.local, .project].compactMap { scope in files.first { $0.scope == scope && $0.project == plugin.project } }
      let key = pluginKey(plugin)
      let decider = (managed + own + user).first { entries[$0.url]?[key] is Bool }
      let isOn = decider.flatMap { entries[$0.url]?[key] as? Bool } ?? (plugin.scope == .claudeAI || plugin.scope == .managed)
      states[plugin.id] = SwitchState(value: isOn ? .on : .off, isLocked: plugin.scope == .managed || decider?.scope == .managed)
    }

    return states
  }

  /// Sets the plugin's entry in the user's settings in `config` for a user or claude.ai plugin, or its project's local settings for a
  /// project or local one, which outrank the shared file and stay out of the repository. A managed plugin's switch belongs to the Mac's
  /// administrator.
  public static func setPlugin(_ plugin: Plugin, on: Bool, config: URL) async throws {
    let file: URL? = switch plugin.scope {
    case .user, .claudeAI: config.appending(path: "settings.json")
    case .project, .local: plugin.project?.appending(path: ".claude/settings.local.json")
    case .managed: nil
    }
    guard let file else { return }

    try await ClaudeJSONFile.update(file, [.set(["enabledPlugins", pluginKey(plugin)], to: on)])
  }

  // MARK: MCP servers

  /// The `.claude.json` keys of the projects whose `disabledMcpServers` list decides a user or local server: its own, or every one of
  /// `projects` for a user server.
  private static func switchProjects(of server: Server, projects: [URL]) -> [String] {
    (server.project.map { [$0] } ?? projects).map(\.standardizedFileURL.path)
  }

  /// Each server's switch, by id. A user or local server's comes from the `disabledMcpServers` list `/mcp` keeps per project in
  /// `.claude.json` at `state`, across `projects` for a user server. A project server from `.mcp.json` is off when the
  /// `disabledMcpjsonServers` list of any of `files` that reach its project names it, and locked when a file other than the project's
  /// local one does. Theseus runs the CLI in print mode, which connects a `.mcp.json` server that no file approves, so only a rejection
  /// turns one off.
  public static func serverStates(_ servers: [Server], state: URL, files: [SettingsFile], projects: [URL]) -> [String: SwitchState] {
    let entries = jsonObject(at: state)["projects"] as? [String: Any] ?? [:]
    let rejections = Dictionary(files.map { ($0.url, Set($0.contents["disabledMcpjsonServers"] as? [String] ?? [])) }) { first, _ in first }
    var disabled: [String: Set<String>] = [:]
    var states: [String: SwitchState] = [:]

    for server in servers {
      if server.scope == .project {
        let rejecting = files.filter { ($0.project == nil || $0.project == server.project) && rejections[$0.url]?.contains(server.name) == true }
        states[server.id] = SwitchState(value: rejecting.isEmpty ? .on : .off, isLocked: rejecting.contains { $0.scope != .local })
        continue
      }

      let offs = switchProjects(of: server, projects: projects).map { path in
        if disabled[path] == nil { disabled[path] = Set((entries[path] as? [String: Any])?["disabledMcpServers"] as? [String] ?? []) }

        return disabled[path]?.contains(server.name) == true
      }
      let value: Switch = switch (offs.contains(true), offs.contains(false)) {
      case (false, _): .on
      case (true, false): .off
      case (true, true): .mixed
      }
      states[server.id] = SwitchState(value: value, isLocked: false)
    }

    return states
  }

  /// Turns the server on or off. A project server from `.mcp.json` moves between `enabledMcpjsonServers` and `disabledMcpjsonServers`
  /// in its project's local settings. A user or local server leaves or joins the `disabledMcpServers` list of its project, or of every
  /// one of `projects` for a user server, under the CLI's lock on `state`.
  public static func setServer(_ server: Server, on: Bool, state: URL, projects: [URL]) async throws {
    if server.scope == .project, let project = server.project {
      let (add, drop) = on ? ("enabledMcpjsonServers", "disabledMcpjsonServers") : ("disabledMcpjsonServers", "enabledMcpjsonServers")
      return try await ClaudeJSONFile.update(project.appending(path: ".claude/settings.local.json"), [.remove(server.name, from: [drop]), .insert(server.name, into: [add])])
    }

    let edits = switchProjects(of: server, projects: projects).map { path -> ClaudeJSONFile.Edit in
      let list = ["projects", path, "disabledMcpServers"]
      return on ? .remove(server.name, from: list) : .insert(server.name, into: list)
    }
    try await ClaudeJSONFile.update(state, locked: true, edits)
  }
}
