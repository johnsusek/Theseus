import ClaudeWorkspace
import Foundation

/// Whether the CLI loads a plugin or connects to an MCP server, read from and written to the files where `/plugin` and `/mcp` keep it.
extension ClaudeConfig {
  /// A user-scope MCP server is on in some projects and off in others.
  public enum Switch: Sendable, Equatable {
    case on, off, mixed
  }

  // MARK: Plugins

  /// The key in `enabledPlugins`: `<name>@<marketplace>`, or `<name>@synced` for a plugin claude.ai syncs.
  public static func pluginKey(_ plugin: Plugin) -> String { "\(plugin.name)@\(plugin.scope == .claudeAI ? "synced" : plugin.marketplace)" }

  /// The settings file holding the plugin's switch: the user's for a user or claude.ai plugin, the project's shared or local file, the
  /// Mac's managed file.
  public static func pluginFile(_ plugin: Plugin, config: URL, managed: URL) -> URL? {
    switch plugin.scope {
    case .user, .claudeAI: config.appending(path: "settings.json")
    case .managed: managed.appending(path: "managed-settings.json")
    case .project: plugin.project?.appending(path: ".claude/settings.json")
    case .local: plugin.project?.appending(path: ".claude/settings.local.json")
    }
  }

  /// Each plugin's switch in its own file, by id. A marketplace plugin the file leaves out is off; a claude.ai or managed one is on.
  public static func pluginStates(_ plugins: [Plugin], config: URL, managed: URL) -> [String: Bool] {
    var entries: [URL: [String: Any]] = [:]
    var states: [String: Bool] = [:]

    for plugin in plugins {
      guard let file = pluginFile(plugin, config: config, managed: managed) else { continue }

      if entries[file] == nil { entries[file] = jsonObject(at: file)["enabledPlugins"] as? [String: Any] ?? [:] }

      states[plugin.id] = entries[file]?[pluginKey(plugin)] as? Bool ?? (plugin.scope == .claudeAI || plugin.scope == .managed)
    }

    return states
  }

  /// Sets the plugin's entry in its own file, keeping the rest. A managed plugin's switch belongs to the Mac's administrator.
  public static func setPlugin(_ plugin: Plugin, on: Bool, config: URL, managed: URL) async throws {
    guard plugin.scope != .managed, let file = pluginFile(plugin, config: config, managed: managed) else { return }

    try await ClaudeJSONFile.update(file) { contents in
      var enabled = contents["enabledPlugins"] as? [String: Any] ?? [:]
      enabled[pluginKey(plugin)] = on
      contents["enabledPlugins"] = enabled
    }
  }

  // MARK: MCP servers

  /// The projects whose `disabledMcpServers` list decides a server: its own, or every one of `projects` for a user server.
  private static func switchProjects(of server: Server, projects: [URL]) -> [String] {
    (server.project.map { [$0] } ?? projects).map(\.standardizedFileURL.path)
  }

  /// Each server's switch, by id, from the `disabledMcpServers` list `/mcp` keeps per project in `.claude.json` at `state`.
  public static func serverStates(_ servers: [Server], state: URL, projects: [URL]) -> [String: Switch] {
    let entries = jsonObject(at: state)["projects"] as? [String: Any] ?? [:]
    let disabled = { (path: String) in Set((entries[path] as? [String: Any])?["disabledMcpServers"] as? [String] ?? []) }
    var lists: [String: Set<String>] = [:]
    var states: [String: Switch] = [:]

    for server in servers {
      let offs = switchProjects(of: server, projects: projects).map { path in
        if lists[path] == nil { lists[path] = disabled(path) }

        return lists[path]?.contains(server.name) == true
      }

      if offs.allSatisfy({ !$0 }) {
        states[server.id] = .on
      } else {
        states[server.id] = offs.allSatisfy { $0 } ? .off : .mixed
      }
    }

    return states
  }

  /// Turns the server on or off in its project, or in every one of `projects` for a user server, under the CLI's lock on `state`.
  /// Turning on leaves alone a project the file has no entry for.
  public static func setServer(_ server: Server, on: Bool, state: URL, projects: [URL]) async throws {
    let paths = switchProjects(of: server, projects: projects)

    try await ClaudeJSONFile.update(state, locked: true) { contents in
      var entries = contents["projects"] as? [String: Any] ?? [:]

      for path in paths {
        guard on == false || entries[path] != nil else { continue }

        var entry = entries[path] as? [String: Any] ?? [:]
        var disabled = (entry["disabledMcpServers"] as? [String] ?? []).filter { $0 != server.name }

        if !on { disabled.append(server.name) }

        entry["disabledMcpServers"] = disabled
        entries[path] = entry
      }

      contents["projects"] = entries
    }
  }
}
