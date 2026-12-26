import ClaudeEngine
import Foundation
import Testing
import TheseusCore

/// Builds a config folder, a `.claude.json` and two projects in a temporary folder.
struct ClaudeConfigTests {
  let base = FileManager.default.temporaryDirectory.appending(path: "claude-config-\(UUID().uuidString)").resolvingSymlinksInPath()
  var config: URL { base.appending(path: "config") }
  var state: URL { base.appending(path: "claude.json") }
  var app: URL { base.appending(path: "App") }
  var site: URL { base.appending(path: "Site") }

  func write(_ text: String, _ path: String) throws {
    let url = base.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
  }

  func skill(_ description: String) -> String { "---\nname: ignored\ndescription: \(description)\n---\n\nBody.\n" }

  func cleanUp() { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

  @Test func readsInstructionsAtEveryScope() throws {
    defer { cleanUp() }
    try write("# User", "config/CLAUDE.md")
    try write("Swift", "config/rules/lang/swift.md")
    try write("Hidden", "config/rules/.draft.md")
    try write("# Managed", "managed/CLAUDE.md")
    try write("# App", "App/CLAUDE.md")
    try write("# Agents", "App/AGENTS.md")
    try write("Mine", "App/CLAUDE.local.md")
    try write("Tests", "App/.claude/rules/tests.md")
    try write("# Site", "Site/.claude/CLAUDE.md")

    let files = ClaudeConfig.instructions(config: config, managed: base.appending(path: "managed"), projects: [app, site, base.appending(path: "Gone")])
    #expect(files.map(\.name) == ["CLAUDE.md", "rules/lang/swift.md", "CLAUDE.md", "CLAUDE.md", "AGENTS.md", ".claude/rules/tests.md", "CLAUDE.local.md", ".claude/CLAUDE.md"])
    #expect(files.map(\.scope) == [.user, .user, .managed, .project, .project, .project, .local, .project])
    #expect(files.map(\.project) == [nil, nil, nil, app, app, app, app, site])
    #expect(files[1].url == config.appending(path: "rules/lang/swift.md"))
  }

  @Test func readsSkillsAndCommands() throws {
    defer { cleanUp() }
    try write(skill("Writes prose."), "config/skills/writer/SKILL.md")
    try write("No skill file", "config/skills/empty/notes.txt")
    try write(skill("Hidden."), "config/skills/.hidden/SKILL.md")
    try write(skill("Commits staged changes."), "config/commands/git/commit.md")
    try write(#"{"skills": [{"name": "pdf"}, {"name": "gone"}]}"#, "config/skills/synced/account/manifest.json")
    try write(skill("Reads PDFs."), "config/skills/synced/account/pdf/SKILL.md")
    try write(skill("Ships a release."), "App/.claude/skills/release/SKILL.md")
    try write("Plain command", "App/.claude/commands/deploy.md")

    let skills = ClaudeConfig.skills(config: config, projects: [app, site])
    #expect(skills.map(\.name) == ["writer", "git:commit", "pdf", "release", "deploy"])
    #expect(skills.map(\.scope) == [.user, .user, .claudeAI, .project, .project])
    #expect(skills.map(\.summary) == ["Writes prose.", "Commits staged changes.", "Reads PDFs.", "Ships a release.", ""])
    #expect(skills[3].project == app)
  }

  @Test func readsAgents() throws {
    defer { cleanUp() }
    try write("---\nname: reviewer\ndescription: Reviews a change.\n---\n\nBody.\n", "config/agents/review.md")
    try write("No frontmatter", "config/agents/team/helper.md")
    try write("---\ndescription: Hidden.\n---\n", "config/agents/.hidden/secret.md")
    try write("---\ndescription: Builds.\n---\n", "App/.claude/agents/builder.md")

    let agents = ClaudeConfig.agents(config: config, projects: [app, site])
    #expect(agents.map(\.name) == ["reviewer", "helper", "builder"])
    #expect(agents.map(\.scope) == [.user, .user, .project])
    #expect(agents.map(\.summary) == ["Reviews a change.", "", "Builds."])
    #expect(agents[2].project == app)
  }

  @Test func readsPluginsOfTheProjectsAskedAbout() throws {
    defer { cleanUp() }
    let installed = """
      {"version": 2, "plugins": {
        "tool@market": [{"scope": "user", "installPath": "\(base.path)/cache/tool", "version": "1.2.0"}],
        "lint@market": [{"scope": "project", "projectPath": "\(app.path)", "installPath": "\(base.path)/cache/lint", "version": "0.3.0"}, {"scope": "local", "projectPath": "\(base.path)/Elsewhere", "installPath": "\(base.path)/cache/lint", "version": "0.3.0"}]
      }}
      """
    try write(installed, "config/plugins/installed_plugins.json")
    try write(#"{"name": "tool", "description": "Draws things."}"#, "cache/tool/.claude-plugin/plugin.json")
    try write("# Tool", "cache/tool/README.md")
    try write(#"{"name": "lint", "description": "Lints."}"#, "cache/lint/.claude-plugin/plugin.json")
    try write(#"{"plugins": [{"name": "resume", "description": "Builds the resume.", "version": "0003"}]}"#, "config/plugins/synced/account/manifest.json")
    try write("{}", "config/plugins/synced/account/resume~g2/.claude-plugin/plugin.json")

    let plugins = ClaudeConfig.plugins(config: config, projects: [app]).sorted { $0.name < $1.name }
    #expect(plugins.map(\.name) == ["lint", "resume", "tool"])
    #expect(plugins.map(\.scope) == [.project, .claudeAI, .user])
    #expect(plugins.map(\.project) == [app, nil, nil])
    #expect(plugins.map(\.summary) == ["Lints.", "Builds the resume.", "Draws things."])
    #expect(plugins.map(\.version) == ["0.3.0", "0003", "1.2.0"])
    #expect(plugins.map { $0.file?.lastPathComponent } == ["plugin.json", "plugin.json", "README.md"])
    #expect(plugins[2].marketplace == "market")
  }

  @Test func readsServersWithoutSecrets() throws {
    defer { cleanUp() }
    let json = """
      {"mcpServers": {"remote": {"type": "http", "url": "https://example.com/mcp", "headers": {"Authorization": "Bearer secret"}}},
       "projects": {"\(app.path)": {"mcpServers": {"local": {"type": "stdio", "command": "npx", "args": ["-y", "server"], "env": {"TOKEN": "secret"}}}}}}
      """
    try write(json, "claude.json")
    try write(#"{"mcpServers": {"shared": {"command": "node", "args": ["dist/mcp.js"]}}}"#, "Site/.mcp.json")

    let servers = ClaudeConfig.servers(state: state, projects: [app, site])
    #expect(servers.map(\.name) == ["remote", "local", "shared"])
    #expect(servers.map(\.scope) == [.user, .local, .project])
    #expect(servers.map(\.project) == [nil, app, site])
    #expect(servers.map(\.launch) == ["https://example.com/mcp", "npx -y server", "node dist/mcp.js"])
    #expect(servers.map(\.file) == [state, state, site.appending(path: ".mcp.json")])
    #expect(!servers.map(\.definition).joined().contains("secret"))
    #expect(servers[1].definition.contains(#""TOKEN" : "\#(ClaudeConfig.hidden)""#))
  }

  @Test func defersServersUnlessTheyAlwaysLoad() throws {
    defer { cleanUp() }
    try write(#"{"mcpServers": {"on": {"command": "a", "alwaysLoad": true}, "off": {"command": "a", "alwaysLoad": false}, "unset": {"command": "a"}}}"#, "claude.json")

    let servers = ClaudeConfig.servers(state: state, projects: [])
    #expect(Set(servers.filter(\.isDeferred).map(\.name)) == ["off", "unset"])
  }

  @Test func matchesStatusesToTheirServers() throws {
    defer { cleanUp() }
    try write(#"{"mcpServers": {"docs": {"command": "docs"}}, "projects": {"\#(app.path)": {"mcpServers": {"db": {"command": "db"}}}}}"#, "claude.json")
    let servers = ClaudeConfig.servers(state: state, projects: [app, site])
    let report = { (json: String) in try JSONDecoder().decode([McpServerStatus].self, from: Data(json.utf8)) }
    let reports = [
      site.path: try report(#"[{"name": "docs", "status": "connected", "scope": "user", "tools": [{"name": "query"}]}, {"name": "db", "status": "failed", "scope": "local"}]"#),
      app.path: try report(#"[{"name": "db", "status": "needs-auth", "scope": "local"}]"#)
    ]

    #expect(servers[0].status(in: reports)?.status == "connected")
    #expect(servers[0].status(in: reports)?.tools?.count == 1)
    #expect(servers[1].status(in: reports)?.status == "needs-auth")
    #expect(servers[1].status(in: [site.path: reports[site.path] ?? []]) == nil)
  }
}
