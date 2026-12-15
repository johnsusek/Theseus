import Foundation

extension UserScope {
  struct PluginParts {
    var skills: [Skill] = []
    var subagents: [Subagent] = []
    var hooks: [Hook] = []
    var servers: [Server] = []

    var contents: Plugin.Contents { Plugin.Contents(skills: skills.count, subagents: subagents.count, hooks: hooks.count, servers: servers.count) }
  }

  /// Plugins installed at user scope, enabled when settings' `enabledPlugins` says so, and claude.ai's, which are always enabled.
  static func plugins(in config: URL, settings: [String: Any], usage: Usage) -> [Plugin] {
    let installed = jsonObject(at: config.appending(path: "plugins/installed_plugins.json"))["plugins"] as? [String: Any] ?? [:]
    let enabled = settings["enabledPlugins"] as? [String: Any] ?? [:]
    var plugins: [Plugin] = []

    for (id, value) in installed {
      guard let entry = (value as? [[String: Any]] ?? []).first(where: { $0["scope"] as? String == "user" }) else { continue }

      let name = id.split(separator: "@", maxSplits: 1).first.map(String.init) ?? id
      let marketplace = id.split(separator: "@", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
      let folder = (entry["installPath"] as? String).map { URL(filePath: $0, directoryHint: .isDirectory) }
      let used = usage.plugins[id]
      plugins.append(Plugin(id: id, name: name, marketplace: marketplace, version: entry["version"] as? String ?? "", isEnabled: enabled[id] as? Bool == true, folder: folder, file: folder.flatMap(pluginFile), contents: .init(), uses: used?.count ?? 0, lastUsed: used?.last))
    }

    for account in visibleFolders(in: config.appending(path: "plugins/synced")) {
      let entries = jsonObject(at: account.appending(path: "manifest.json"))["plugins"] as? [[String: Any]] ?? []
      let folders = visibleFolders(in: account)

      for entry in entries {
        guard let name = entry["name"] as? String else { continue }

        let id = "\(name)@synced"
        let folder = folders.last { $0.lastPathComponent == name || $0.lastPathComponent.hasPrefix("\(name)~") }
        let used = usage.plugins[id]
        plugins.append(Plugin(id: id, name: name, marketplace: nil, version: entry["version"] as? String ?? "", isEnabled: true, folder: folder, file: folder.flatMap(pluginFile), contents: .init(), uses: used?.count ?? 0, lastUsed: used?.last))
      }
    }

    return plugins
  }

  private static func pluginFile(in folder: URL) -> URL? {
    [folder.appending(path: "README.md"), folder.appending(path: ".claude-plugin/plugin.json")].first { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// The skills, commands, subagents, hooks and servers in a plugin's folder; any may be absent.
  static func parts(of plugin: Plugin, usage: Usage) -> PluginParts {
    guard let folder = plugin.folder else { return PluginParts() }

    let source = Source.plugin(plugin.name)
    let hooksFile = folder.appending(path: "hooks/hooks.json")
    let serversFile = folder.appending(path: ".mcp.json")
    let serversJSON = jsonObject(at: serversFile)
    var parts = PluginParts()

    parts.skills = pluginSkills(in: folder.appending(path: "skills"), plugin: plugin.name, usage: usage) + commands(in: folder.appending(path: "commands"), plugin: plugin.name, usage: usage)
    parts.subagents = subagents(in: folder.appending(path: "agents"), plugin: plugin.name)
    parts.hooks = hooks(in: jsonObject(at: hooksFile)["hooks"] as? [String: Any] ?? [:], source: source, file: hooksFile)
    // A plugin's `.mcp.json` holds its servers under `mcpServers` or at its top level.
    parts.servers = servers(in: serversJSON["mcpServers"] as? [String: Any] ?? serversJSON, source: source, definedIn: serversFile)
    return parts
  }
}
