import Foundation
import Testing
@testable import TheseusCore

/// Plugin and MCP server switches, in a config folder, a managed folder, a `.claude.json` and two projects in a temporary folder.
struct ClaudeSwitchesTests {
  let base = FileManager.default.temporaryDirectory.appending(path: "claude-switches-\(UUID().uuidString)").resolvingSymlinksInPath()
  var config: URL { base.appending(path: "config") }
  var state: URL { base.appending(path: "claude.json") }
  var app: URL { base.appending(path: "App") }
  var site: URL { base.appending(path: "Site") }
  var files: [ClaudeConfig.SettingsFile] { ClaudeConfig.settingsFiles(config: config, managed: base.appending(path: "managed"), projects: [app, site]) }

  func write(_ text: String, _ path: String) throws {
    let url = base.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
  }

  func object(_ path: String) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: Data(contentsOf: base.appending(path: path))) as? [String: Any] ?? [:]
  }

  func cleanUp() { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

  func plugin(_ name: String, _ scope: ClaudeConfig.Scope, project: URL? = nil) -> ClaudeConfig.Plugin {
    ClaudeConfig.Plugin(name: name, marketplace: scope == .claudeAI ? "" : "market", scope: scope, project: project, version: "", summary: "", file: nil)
  }

  func server(_ name: String, _ scope: ClaudeConfig.Scope, project: URL? = nil) -> ClaudeConfig.Server {
    ClaudeConfig.Server(name: name, scope: scope, project: project, file: state, launch: "", definition: "")
  }

  @Test func resolvesEachPluginFromTheHighestFileThatNamesIt() throws {
    defer { cleanUp() }
    try write(#"{"enabledPlugins": {"tool@market": true, "resume@synced": false, "lint@market": true, "org@market": true}}"#, "config/settings.json")
    try write(#"{"enabledPlugins": {"lint@market": false, "fmt@market": true}}"#, "App/.claude/settings.json")
    try write(#"{"enabledPlugins": {"lint@market": true}}"#, "App/.claude/settings.local.json")
    try write(#"{"enabledPlugins": {"fmt@market": true}}"#, "managed/managed-settings.json")
    try write(#"{"enabledPlugins": {"fmt@market": false}}"#, "managed/managed-settings.d/10-policy.json")
    let plugins = [
      plugin("tool", .user), plugin("resume", .claudeAI), plugin("lint", .project, project: app), plugin("lint", .project, project: site), plugin("gone", .user),
      plugin("synced", .claudeAI), plugin("org", .managed), plugin("fmt", .project, project: app)
    ]

    let states = ClaudeConfig.pluginStates(plugins, files: files)
    #expect(plugins.map { states[$0.id]?.value } == [.on, .off, .on, .on, .off, .on, .on, .off])
    #expect(plugins.map { states[$0.id]?.isLocked } == [false, false, false, false, false, false, true, true])
  }

  @Test func setsAPluginInTheUsersOrTheProjectsLocalFile() async throws {
    defer { cleanUp() }
    try write(#"{"permissions": {"allow": ["Bash(ls)"]}, "enabledPlugins": {"lint@market": true}}"#, "App/.claude/settings.local.json")

    try await ClaudeConfig.setPlugin(plugin("lint", .local, project: app), on: false, config: config)
    try await ClaudeConfig.setPlugin(plugin("fmt", .project, project: site), on: false, config: config)
    try await ClaudeConfig.setPlugin(plugin("resume", .claudeAI), on: false, config: config)
    try await ClaudeConfig.setPlugin(plugin("org", .managed), on: false, config: config)

    let local = try object("App/.claude/settings.local.json")
    #expect(local["enabledPlugins"] as? [String: Bool] == ["lint@market": false])
    #expect((local["permissions"] as? [String: [String]])?["allow"] == ["Bash(ls)"])
    #expect(try object("Site/.claude/settings.local.json")["enabledPlugins"] as? [String: Bool] == ["fmt@market": false])
    #expect(!FileManager.default.fileExists(atPath: site.appending(path: ".claude/settings.json").path))
    #expect(try object("config/settings.json")["enabledPlugins"] as? [String: Bool] == ["resume@synced": false])
    #expect(!FileManager.default.fileExists(atPath: base.appending(path: "managed").path))
  }

  @Test func readsServerSwitchesFromTheFilesThatGovernThem() throws {
    defer { cleanUp() }
    try write(#"{"projects": {"\#(app.path)": {"disabledMcpServers": ["docs", "db", "web"]}, "\#(site.path)": {}}}"#, "claude.json")
    try write(#"{"disabledMcpjsonServers": ["web"], "enabledMcpjsonServers": ["db"]}"#, "Site/.claude/settings.local.json")
    try write(#"{"disabledMcpjsonServers": ["shared"]}"#, "Site/.claude/settings.json")
    try write(#"{"disabledMcpjsonServers": ["blocked"]}"#, "managed/managed-settings.d/10-mcp.json")
    let servers = [
      server("docs", .user), server("db", .local, project: app), server("web", .project, project: app), server("web", .project, project: site),
      server("shared", .project, project: site), server("blocked", .project, project: app), server("db", .project, project: site)
    ]

    let states = ClaudeConfig.serverStates(servers, state: state, files: files, projects: [app, site])
    #expect(servers.map { states[$0.id]?.value } == [.mixed, .off, .on, .off, .off, .off, .on])
    #expect(servers.map { states[$0.id]?.isLocked } == [false, false, false, false, true, true, false])
  }

  @Test func turnsAServerOffAndOnInEveryProjectForAUserServer() async throws {
    defer { cleanUp() }
    try write(#"{"numStartups": 3, "projects": {"\#(app.path)": {"disabledMcpServers": ["other"]}}}"#, "claude.json")
    let docs = server("docs", .user)

    try await ClaudeConfig.setServer(docs, on: false, state: state, projects: [app, site])
    var projects = try object("claude.json")["projects"] as? [String: [String: [String]]]
    #expect(projects?[app.path]?["disabledMcpServers"] == ["other", "docs"])
    #expect(projects?[site.path]?["disabledMcpServers"] == ["docs"])

    try await ClaudeConfig.setServer(docs, on: true, state: state, projects: [app, site])
    projects = try object("claude.json")["projects"] as? [String: [String: [String]]]
    #expect(projects?[app.path]?["disabledMcpServers"] == ["other"])
    #expect(projects?[site.path]?["disabledMcpServers"] == [])
    #expect(try object("claude.json")["numStartups"] as? Int == 3)
  }

  @Test func switchesAProjectServerInTheProjectsLocalSettings() async throws {
    defer { cleanUp() }
    try write(#"{"enabledMcpjsonServers": ["web", "other"]}"#, "App/.claude/settings.local.json")
    let web = server("web", .project, project: app)

    try await ClaudeConfig.setServer(web, on: false, state: state, projects: [app, site])
    var local = try object("App/.claude/settings.local.json")
    #expect(local["enabledMcpjsonServers"] as? [String] == ["other"])
    #expect(local["disabledMcpjsonServers"] as? [String] == ["web"])
    #expect(ClaudeConfig.serverStates([web], state: state, files: files, projects: [app])[web.id]?.value == .off)

    try await ClaudeConfig.setServer(web, on: true, state: state, projects: [app, site])
    local = try object("App/.claude/settings.local.json")
    #expect(local["enabledMcpjsonServers"] as? [String] == ["other", "web"])
    #expect(local["disabledMcpjsonServers"] as? [String] == [])
    #expect(!FileManager.default.fileExists(atPath: state.path))
  }
}
