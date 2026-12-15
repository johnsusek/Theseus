import Foundation
import Testing
import ClaudeEngine
@testable import ClaudeWorkspace

/// Reads `Fixtures/UserScope`, copied to a temporary folder so `installed_plugins.json` can hold the absolute paths the CLI writes.
struct UserScopeTests {
  let base = FileManager.default.temporaryDirectory.appending(path: "user-scope-\(UUID().uuidString)").resolvingSymlinksInPath()
  var config: URL { base.appending(path: "config") }

  func read() throws -> UserScope {
    let fixture = try #require(Bundle.module.url(forResource: "UserScope", withExtension: nil, subdirectory: "Fixtures"))
    try FileManager.default.copyItem(at: fixture, to: base)

    let installed = config.appending(path: "plugins/installed_plugins.json")
    try String(contentsOf: installed, encoding: .utf8).replacingOccurrences(of: "{config}", with: config.path).write(to: installed, atomically: true, encoding: .utf8)
    // A link with no target cannot travel in the test bundle, so it is made here.
    try FileManager.default.createSymbolicLink(atPath: config.appending(path: "agents/dead.md").path, withDestinationPath: "../nowhere.md")
    return UserScope.read(config: config, state: base.appending(path: "claude.json"), managed: base.appending(path: "managed"), agents: base.appending(path: "agents-home"), now: now)
  }

  /// A few days after the fixture's last use of a skill.
  let now = Date(timeIntervalSince1970: 1_797_300_000)

  /// A recorded probe reply, its paths pointed at the copied fixture.
  func reply(_ name: String) throws -> JSONValue {
    let text = try String(contentsOf: base.appending(path: "probe/\(name).json"), encoding: .utf8).replacingOccurrences(of: "{config}", with: config.path)
    return try JSONValue(parsing: Data(text.utf8))
  }

  func probe() throws -> UserScope.Probe {
    var probe = UserScope.Probe()
    probe.initialize = try JSONDecoder().decode(InitializeInfo.self, from: Data(contentsOf: base.appending(path: "probe/initialize.json")))
    probe.contextUsage = try reply("context")
    probe.servers = try reply("servers")["mcpServers"]
    return probe
  }

  func check(_ id: UserScope.Check.ID, in scope: UserScope) throws -> UserScope.Check { try #require(scope.checks.first { $0.id == id }) }

  func cleanUp() { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

  @Test func readsInstructions() throws {
    let scope = try read()
    defer { cleanUp() }

    #expect(scope.instructions.map(\.name) == ["CLAUDE.md", "rules/swift.md", "CLAUDE.md"])
    #expect(scope.instructions.map(\.source) == [.personal, .personal, .managed])
    #expect(scope.instructions[0].size > 0)
  }

  @Test func readsSkillsAndCommands() throws {
    let scope = try read()
    defer { cleanUp() }

    #expect(scope.skills.map(\.name) == ["bare", "draw", "git:commit", "linked", "pdf", "resume:compile", "review", "tool:draw", "tool:go", "writer", "writer"])

    let skills = Dictionary(scope.skills.map { ($0.name, $0) }) { first, second in first.isCommand ? second : first }
    #expect(skills["writer"]?.summary == "Writes prose.")
    #expect(skills["writer"]?.uses == 3)
    #expect(skills["writer"]?.lastUsed == Date(timeIntervalSince1970: 1_797_000_000))
    #expect(skills["pdf"]?.source == .claudeAI)
    #expect(skills["pdf"]?.uses == 2)
    #expect(skills["tool:draw"]?.source == .plugin("tool"))
    #expect(skills["tool:draw"]?.uses == 1)
    #expect(skills["git:commit"]?.summary == "Commits: staged only.")
    #expect(skills["git:commit"]?.isCommand == true)
    #expect(skills["review"]?.uses == 0)
    #expect(skills["review"]?.lastUsed == nil)
  }

  @Test func readsSubagents() throws {
    let scope = try read()
    defer { cleanUp() }

    #expect(scope.subagents.map(\.name) == ["tester", "tool:helper"])
    #expect(scope.subagents[0].model == "sonnet")
    #expect(scope.subagents[0].summary == "Runs the tests.")
    #expect(scope.subagents[1].source == .plugin("tool"))
  }

  @Test func readsPlugins() throws {
    let scope = try read()
    defer { cleanUp() }

    #expect(scope.plugins.map(\.id) == ["off@market", "resume@synced", "tool@market"])

    let plugins = Dictionary(uniqueKeysWithValues: scope.plugins.map { ($0.id, $0) })
    #expect(plugins["tool@market"]?.isEnabled == true)
    #expect(plugins["tool@market"]?.marketplace == "market")
    #expect(plugins["tool@market"]?.version == "1.2.0")
    #expect(plugins["tool@market"]?.file?.lastPathComponent == "README.md")
    #expect(plugins["tool@market"]?.contents == .init(skills: 2, subagents: 1, hooks: 1, servers: 1))
    #expect(plugins["tool@market"]?.uses == 5)
    #expect(plugins["off@market"]?.isEnabled == false)
    #expect(plugins["off@market"]?.contents == .init(skills: 1))
    #expect(plugins["off@market"]?.file?.lastPathComponent == "plugin.json")
    #expect(plugins["resume@synced"]?.marketplace == nil)
    #expect(plugins["resume@synced"]?.isEnabled == true)
    #expect(plugins["resume@synced"]?.folder?.lastPathComponent == "resume~g2")
  }

  @Test func readsServersWithoutSecrets() throws {
    let scope = try read()
    defer { cleanUp() }

    #expect(scope.servers.map(\.name) == ["broken", "local", "remote", "tool-server"])

    let local = scope.servers[1]
    #expect(local.kind == .stdio)
    #expect(local.command == "npx")
    #expect(local.arguments == ["-y", "server"])
    #expect(local.environmentKeys == ["TOKEN"])
    #expect(local.definedIn?.lastPathComponent == "claude.json")
    #expect(scope.servers[2].kind == .http)
    #expect(scope.servers[2].address == "https://example.com/mcp")
    #expect(scope.servers[2].headerKeys == ["Authorization"])
    #expect(scope.servers[3].source == .plugin("tool"))
    #expect(!String(describing: scope.servers).contains("secret"))
  }

  @Test func readsHooksAndPermissions() throws {
    let scope = try read()
    defer { cleanUp() }

    #expect(scope.hooks.map(\.event) == ["PreToolUse", "Stop", "Stop", "SessionStart"])
    #expect(scope.hooks.map(\.command) == ["echo pre", "say done", "Check the work.", "tool-start"])
    #expect(scope.hooks[0].matcher == "Bash")
    #expect(scope.hooks[3].source == .plugin("tool"))
    #expect(Set(scope.hooks.map(\.id)).count == scope.hooks.count)
    #expect(scope.permissions.map(\.rule) == ["Bash(ls:*)", "Bash(git push:*)", "Read(.env)", "~/Shared", "WebFetch"])
    #expect(scope.permissions.map(\.behavior) == [.allow, .ask, .deny, .directory, .deny])
    #expect(scope.permissions[4].source == .managed)
  }

  @Test func missingFoldersAreEmpty() {
    let nothing = base.appending(path: "nothing")
    var scope = UserScope.read(config: nothing, state: base.appending(path: "nothing.json"), managed: nothing, agents: nothing)

    #expect(scope.checks.allSatisfy { $0.status == .passed || $0.status == .running })
    scope.checks = []
    #expect(scope == UserScope())
  }

  @Test func frontmatterKeepsSingleLineValues() {
    let fields = frontmatter(of: "---\nname: \"quoted \\\"one\\\"\"\ndescription: |\n  spans lines\ntools:\n  - Read\nmodel: 'it''s'\n---\nname: body\n")

    #expect(fields == ["name": "quoted \"one\"", "description": "", "tools": "", "model": "it's"])
    #expect(frontmatter(of: "name: no fence\n").isEmpty)
    #expect(frontmatter(of: "---\nname: memo\nmetadata:\n  type: project\n  - skipped\n---\n") == ["name": "memo", "metadata": "", "metadata.type": "project"])
  }

  // MARK: Disk checks

  @Test func diskChecksFindOneFailureEach() throws {
    let scope = try read()
    defer { cleanUp() }

    let names = { (id: UserScope.Check.ID) in try check(id, in: scope).items.map(\.name) }
    let reasons = { (id: UserScope.Check.ID) in try check(id, in: scope).items.map(\.reason) }

    #expect(try names(.settingsFiles) == ["skills/synced/broken/manifest.json"])
    #expect(try names(.skillsComplete) == ["empty", "bare"])
    #expect(try reasons(.skillsComplete) == [.noSkillFile, .noDescription])
    #expect(try names(.skillLinks) == ["agents/dead.md"])
    #expect(try reasons(.skillLinks) == [.text("../nowhere.md")])
    #expect(try names(.uniqueNames) == ["writer", "writer"])
    #expect(try Set(names(.uniqueContent)) == ["draw", "tool:draw"])
    #expect(try names(.copies) == ["writer"])
    #expect(try reasons(.copies) == [.differs])
    #expect(try check(.inUse, in: scope).status == .warning)
    #expect(try names(.inUse) == ["draw", "linked", "resume:compile"])
    #expect(try reasons(.inUse) == [.notUsed, .notUsed, .notUsed])
    #expect(try names(.pluginsInstalled) == ["gone@market"])
    #expect(try reasons(.pluginsInstalled) == [.notInstalled])
    #expect(try names(.synced) == ["plugins/synced/account/manifest.json"])
    #expect(try names(.serverCommands) == ["broken"])

    for id in [UserScope.Check.ID.settingsFiles, .skillsComplete, .skillLinks, .uniqueNames, .uniqueContent, .copies, .pluginsInstalled, .synced, .serverCommands] {
      #expect(try check(id, in: scope).status == .failed)
    }

    for id in [UserScope.Check.ID.claudeStarts, .signedIn, .connected, .authenticated] {
      #expect(try check(id, in: scope).status == .running)
    }
  }

  @Test func copiesReadSameWhenTheFilesMatch() throws {
    _ = try read()
    defer { cleanUp() }

    let copy = base.appending(path: "agents-home/skills/writer/SKILL.md")
    try FileManager.default.removeItem(at: copy)
    try FileManager.default.copyItem(at: config.appending(path: "skills/writer/SKILL.md"), to: copy)

    let scope = UserScope.read(config: config, state: base.appending(path: "claude.json"), managed: base.appending(path: "managed"), agents: base.appending(path: "agents-home"), now: now)
    #expect(try check(.copies, in: scope).items.map(\.reason) == [.same])
  }

  // MARK: Probe

  @Test func mergingFillsTokensAndStatus() throws {
    let scope = try read().merging(try probe())
    defer { cleanUp() }

    let baseline = try #require(scope.baseline)
    #expect(baseline.totalTokens == 36_979)
    #expect(baseline.maxTokens == 400_000)
    #expect(baseline.model == "claude-opus-5-5")
    #expect(baseline.categories.first?.id == "system_prompt")
    #expect(baseline.categories.contains { $0.id == "free_space" && $0.kind == "free" })

    #expect(scope.instructions.map(\.tokens) == [120, 30, nil, 15])
    #expect(scope.instructions[3].name.hasSuffix("extra/IMPORTED.md"))

    let skills = Dictionary(scope.skills.map { ($0.name, $0) }) { first, second in first.isCommand ? second : first }
    #expect(skills["writer"]?.tokens == 40)
    #expect(skills["linked"]?.tokens == 25)
    #expect(skills["tool:draw"]?.tokens == 20)
    #expect(skills["pdf"]?.tokens == 30)
    #expect(skills["review"]?.tokens == nil)
    #expect(skills["simplify"]?.source == .builtIn)
    #expect(skills["simplify"]?.summary == "Simplifies the changed code.")
    #expect(skills["simplify"]?.tokens == 16)
    #expect(skills["simplify"]?.file == nil)

    #expect(scope.subagents.map(\.name) == ["Explore", "tester", "tool:helper"])
    #expect(scope.subagents[0].source == .builtIn)
    #expect(scope.subagents[0].model == "haiku")
  }

  @Test func mergingMatchesServersAndAddsConnectors() throws {
    let scope = try read().merging(try probe())
    defer { cleanUp() }

    #expect(scope.servers.map(\.name) == ["broken", "claude.ai Calendar", "claude.ai Docs", "local", "remote", "tool-server"])

    let servers = Dictionary(uniqueKeysWithValues: scope.servers.map { ($0.name, $0) })
    #expect(servers["local"]?.status == "connected")
    #expect(servers["local"]?.tools?.map(\.name) == ["run", "list"])
    #expect(servers["local"]?.tokens == 300)
    #expect(servers["local"]?.deferredTokens == 50)
    #expect(servers["remote"]?.status == "failed")
    #expect(servers["remote"]?.error == "Connection refused")
    #expect(servers["tool-server"]?.status == "connected")
    #expect(servers["claude.ai Docs"]?.source == .claudeAI)
    #expect(servers["claude.ai Docs"]?.definedIn == nil)
    #expect(servers["claude.ai Docs"]?.address == "https://docs.example.com/mcp")
    #expect(servers["claude.ai Docs"]?.tokens == 60)
    #expect(servers["claude.ai Docs"]?.deferredTokens == 70)
    #expect(servers["claude.ai Calendar"]?.status == "needs-auth")
  }

  @Test func probeChecksFollowTheReplies() throws {
    let disk = try read()
    defer { cleanUp() }

    var probe = UserScope.Probe()
    #expect(try check(.claudeStarts, in: disk.merging(probe)).status == .running)

    probe.failure = "claude: command not found"
    let failed = disk.merging(probe)
    #expect(try check(.claudeStarts, in: failed) == UserScope.Check(.claudeStarts, status: .failed, reason: .text("claude: command not found")))
    #expect(try check(.signedIn, in: failed).status == .warning)
    #expect(try check(.connected, in: failed).status == .warning)

    let answered = disk.merging(try self.probe())
    #expect(try check(.claudeStarts, in: answered).status == .passed)
    #expect(try check(.signedIn, in: answered).status == .passed)
    #expect(try check(.connected, in: answered).items.map(\.name) == ["broken", "remote"])
    #expect(try check(.connected, in: answered).items.map(\.reason) == [.text("spawn /nonexistent/server ENOENT"), .text("Connection refused")])
    #expect(try check(.authenticated, in: answered).items.map(\.name) == ["claude.ai Calendar"])
    #expect(try check(.authenticated, in: answered).items.first?.row == "claude.ai#claude.ai Calendar")
    #expect(answered.checks.filter { $0.id == .claudeStarts }.count == 1)
  }

  @Test func pendingServersWaitUntilTheProbeStops() throws {
    let disk = try read()
    defer { cleanUp() }

    var probe = try self.probe()
    probe.servers = [["name": "local", "status": "pending", "scope": "user"]]
    #expect(try check(.connected, in: disk.merging(probe)).status == .running)

    probe.isFinished = true
    #expect(try check(.connected, in: disk.merging(probe)).status == .passed)
  }

  // MARK: Installation Check

  @Test func installationCheckReadsDoctorLines() {
    let output = "Claude Code doctor\n\nRunning: native (2.1.327)\nPath: /usr/local/bin/claude\nAuto-updates: enabled\n\nRemote Control\nControl this session from claude.ai/code\n\nNo installation issues found.\n"
    let check = UserScope.installationCheck(output: output, succeeded: true)

    #expect(check.status == .passed)
    #expect(check.items.map(\.name) == ["Running", "Path", "Auto-updates"])
    #expect(check.items[0].reason == .text("native (2.1.327)"))
    #expect(UserScope.installationCheck(output: output, succeeded: false).status == .failed)
    #expect(UserScope.installationCheck(output: "Running: native\n", succeeded: true).status == .failed)

    let broken = UserScope.installationCheck(output: "Running: native\n- claude command missing or broken\n  Fix: Run claude install to repair the installation.\n- Second issue\n", succeeded: true)
    #expect(broken.status == .failed)
    #expect(broken.items.map(\.name) == ["claude command missing or broken", "Second issue", "Running"])
    #expect(broken.items.map(\.reason) == [.text("Run claude install to repair the installation."), nil, .text("native")])
  }

  @Test func signedOutAccountFailsSignedIn() throws {
    let disk = try read()
    defer { cleanUp() }

    var reply = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: base.appending(path: "probe/initialize.json"))) as? [String: Any])
    reply["account"] = ["tokenSource": "none", "apiProvider": "firstParty"]
    var probe = UserScope.Probe()
    probe.initialize = try JSONDecoder().decode(InitializeInfo.self, from: JSONSerialization.data(withJSONObject: reply))

    #expect(try check(.signedIn, in: disk.merging(probe)).status == .failed)
  }

  // MARK: Upstream

  @Test func upstreamComparesWhatIsInstalled() throws {
    _ = try read()
    defer { cleanUp() }

    try #"{"skills": {"writer": {"source": "owner/skills", "sourceType": "github", "skillPath": "skills/writer/SKILL.md", "skillFolderHash": "old"}, "linked": {"source": "owner/skills", "sourceType": "github", "skillPath": "SKILL.md", "skillFolderHash": "root"}, "elsewhere": {"source": "owner/skills", "sourceType": "github", "skillPath": "skills/elsewhere/SKILL.md", "skillFolderHash": "old"}}}"#.write(to: base.appending(path: "agents-home/.skill-lock.json"), atomically: true, encoding: .utf8)

    let installed = UpstreamCheck.installed(config: config, agents: base.appending(path: "agents-home"))
    #expect(installed.skillRepositories == ["owner/skills"])
    #expect(installed.skills.first { $0.name == "writer" }?.folder == "skills/writer")
    #expect(installed.skills.first { $0.name == "linked" }?.folder == "")
    #expect(installed.plugins == [UpstreamCheck.MarketPlugin(id: "tool@market", name: "tool", repository: "https://github.com/owner/market.git", commit: "aaa111")])

    let tree: [String: Any] = ["sha": "root", "tree": [["path": "skills/writer", "type": "tree", "sha": "new"], ["path": "skills/elsewhere", "type": "tree", "sha": "new"], ["path": "skills/writer/SKILL.md", "type": "blob", "sha": "blob"]]]
    let folders = UpstreamCheck.folders(inTree: tree, wanted: ["", "skills/writer", "skills/elsewhere"])
    #expect(folders == ["": "root", "skills/writer": "new", "skills/elsewhere": "new"])

    let published = UpstreamCheck.Published(fetched: now, cliVersion: "2.1.347", folders: ["owner/skills": folders], heads: ["https://github.com/owner/market.git": "bbb222"])
    let checks = UpstreamCheck.checks(installed, published: published, running: "2.1.327", probeFailed: false, config: config)
    #expect(checks.map(\.status) == [.failed, .failed, .failed])
    #expect(checks[0].items == [UserScope.Item("2.1.327", reason: .newest("2.1.347"))])
    // `elsewhere` is in the lock but not in the config folder, so Claude does not load it.
    #expect(checks[1].items.map(\.name) == ["writer"])
    #expect(checks[2].items.map(\.name) == ["tool"])

    let offline = UpstreamCheck.checks(installed, published: UpstreamCheck.Published(fetched: now, cliVersion: nil, folders: nil, heads: nil), running: "2.1.327", probeFailed: false, config: config)
    #expect(offline.map(\.status) == [.warning, .warning, .warning])
    #expect(offline.map(\.reason) == [.offline, .offline, .offline])
    #expect(UpstreamCheck.checks(installed, published: nil, running: nil, probeFailed: false, config: config).map(\.status) == [.running, .running, .running])
    #expect(UpstreamCheck.isOlder("2.1.99", than: "2.1.347"))
    #expect(!UpstreamCheck.isOlder("2.1.347", than: "2.1.347"))
  }
}
