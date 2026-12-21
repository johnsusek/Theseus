import Foundation
import Testing
@testable import TheseusCore

/// Plugin and MCP server switches, in a config folder, a `.claude.json` and two projects in a temporary folder.
struct ClaudeSwitchesTests {
  let base = FileManager.default.temporaryDirectory.appending(path: "claude-switches-\(UUID().uuidString)").resolvingSymlinksInPath()
  var config: URL { base.appending(path: "config") }
  var managed: URL { base.appending(path: "managed") }
  var state: URL { base.appending(path: "claude.json") }
  var app: URL { base.appending(path: "App") }
  var site: URL { base.appending(path: "Site") }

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

  @Test func readsEachPluginFromItsOwnFile() throws {
    defer { cleanUp() }
    try write(#"{"enabledPlugins": {"tool@market": true, "resume@synced": false}}"#, "config/settings.json")
    try write(#"{"enabledPlugins": {"lint@market": false}}"#, "App/.claude/settings.json")
    try write(#"{"enabledPlugins": {"lint@market": true}}"#, "App/.claude/settings.local.json")
    let plugins = [plugin("tool", .user), plugin("resume", .claudeAI), plugin("lint", .project, project: app), plugin("lint", .local, project: app), plugin("gone", .user), plugin("synced", .claudeAI), plugin("org", .managed)]

    let states = ClaudeConfig.pluginStates(plugins, config: config, managed: managed)
    #expect(plugins.map { states[$0.id] } == [true, false, false, true, false, true, true])
  }

  @Test func setsAPluginInItsOwnFileKeepingTheRest() async throws {
    defer { cleanUp() }
    try write(#"{"permissions": {"allow": ["Bash(ls)"]}, "enabledPlugins": {"lint@market": true}}"#, "App/.claude/settings.local.json")

    try await ClaudeConfig.setPlugin(plugin("lint", .local, project: app), on: false, config: config, managed: managed)
    try await ClaudeConfig.setPlugin(plugin("resume", .claudeAI), on: false, config: config, managed: managed)
    try await ClaudeConfig.setPlugin(plugin("org", .managed), on: false, config: config, managed: managed)

    let local = try object("App/.claude/settings.local.json")
    #expect(local["enabledPlugins"] as? [String: Bool] == ["lint@market": false])
    #expect((local["permissions"] as? [String: [String]])?["allow"] == ["Bash(ls)"])
    #expect(try object("config/settings.json")["enabledPlugins"] as? [String: Bool] == ["resume@synced": false])
    #expect(!FileManager.default.fileExists(atPath: managed.path))
  }

  @Test func readsServerSwitchesPerProject() throws {
    defer { cleanUp() }
    try write(#"{"projects": {"\#(app.path)": {"disabledMcpServers": ["docs", "db"]}, "\#(site.path)": {}}}"#, "claude.json")
    let servers = [
      ClaudeConfig.Server(name: "docs", scope: .user, project: nil, file: state, launch: "", definition: ""),
      ClaudeConfig.Server(name: "db", scope: .local, project: app, file: state, launch: "", definition: ""),
      ClaudeConfig.Server(name: "web", scope: .project, project: site, file: state, launch: "", definition: "")
    ]

    let states = ClaudeConfig.serverStates(servers, state: state, projects: [app, site])
    #expect(servers.map { states[$0.id] } == [.mixed, .off, .on])
  }

  @Test func turnsAServerOffAndOnInEveryProjectForAUserServer() async throws {
    defer { cleanUp() }
    try write(#"{"numStartups": 3, "projects": {"\#(app.path)": {"disabledMcpServers": ["other"]}}}"#, "claude.json")
    let docs = ClaudeConfig.Server(name: "docs", scope: .user, project: nil, file: state, launch: "", definition: "")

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
}
