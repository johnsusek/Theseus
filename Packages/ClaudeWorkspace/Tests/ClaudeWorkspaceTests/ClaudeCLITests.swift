import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

struct ClaudeCLITests {
  func makeCLI() throws -> ClaudeCLI {
    let script = try #require(Bundle.module.url(forResource: "fake_cli", withExtension: "py", subdirectory: "Fixtures"))
    return ClaudeCLI(installation: ClaudeInstallation(executable: script, searchPath: "/usr/bin:/bin"), workingDirectory: FileManager.default.temporaryDirectory)
  }

  @Test func decodesPluginCatalogAndMarketplaces() async throws {
    let cli = try makeCLI()
    let catalog = try await cli.plugins(includeAvailable: true)

    #expect(catalog.installed.map(\.id) == ["demo@market"])
    #expect(catalog.installed.first?.enabled == true)
    #expect(catalog.available.map(\.pluginId) == ["other@market"])
    #expect(catalog.raw["installed"]?.array?.first?["projectEnabled"] == false)
    #expect(try await cli.plugins().available.isEmpty)
    #expect(try await cli.marketplaces().map(\.repo) == ["owner/market"])
  }

  @Test func buildsSubcommandArguments() async throws {
    let cli = try makeCLI()

    #expect(try await cli.installPlugin("demo@market", scope: .project, acceptCommand: "abc")["argv"] == ["plugin", "install", "demo@market", "--json", "--scope", "project", "--accept-command", "abc"])
    let added = try await cli.runJSON(["mcp", "add-json", "--scope", "user", "web", #"{"type":"http","url":"https://x"}"#])
    #expect(added["path"] == "/usr/bin:/bin")
    #expect(try await cli.updatePlugin("demo")["argv"] == ["plugin", "update", "demo", "--json", "--scope", "user"])
  }

  @Test func queryRunsHeadlessAndDecodesStructuredOutput() async throws {
    struct Echo: Decodable { let argv: [String]; let prompt: String; let cwd: String }
    let cli = try makeCLI()
    let echo = try await cli.query("Sort these", system: "Be brief.", schema: ["type": "object"], as: Echo.self)

    #expect(echo.prompt == "Sort these")
    #expect(echo.argv == ["-p", "--model", "haiku", "--tools", "", "--output-format", "json", "--json-schema", #"{"type":"object"}"#, "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands", "--setting-sources", "", "--system-prompt", "Be brief."])
    #expect(echo.cwd.hasSuffix("/ClaudeEngineQuery"))

    await #expect(throws: EngineError.invalidResponse("claude -p: error_max_structured_output_retries")) {
      try await cli.query("refuse", system: "", schema: ["type": "object"], as: Echo.self)
    }
  }

  @Test func failuresCarryStderr() async throws {
    let cli = try makeCLI()

    await #expect(throws: EngineError.commandFailed(command: "fake_cli.py plugin uninstall broken --scope user", stderr: "Plugin broken not found\n")) {
      try await cli.uninstallPlugin("broken")
    }
  }
}

extension ClaudeCLITests {
  @Test func backgroundSessions() async throws {
    let cli = try makeCLI()
    let sessions = try await cli.backgroundSessions(includeCompleted: true)

    #expect(sessions.map(\.id) == ["a333eb89", nil])
    #expect(sessions[0].state == "done")
    #expect(sessions[1].status == "busy")
    #expect(try await cli.startBackgroundSession("reply ok") == "a333eb89")
    await #expect(throws: EngineError.commandFailed(command: "fake_cli.py --bg -- untrusted", stderr: "Workspace not trusted. Run `claude` once and accept the trust prompt, then retry.\n")) {
      _ = try await cli.startBackgroundSession("untrusted")
    }
  }
}

/// Reads real catalogs with the installed CLI. Opt in with CLAUDE_ENGINE_LIVE=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CLAUDE_ENGINE_LIVE"] == "1"), .timeLimit(.minutes(2)))
struct LiveCLITests {
  @Test func realCatalogsDecode() async throws {
    let cli = ClaudeCLI(installation: try await ClaudeInstallation.locate(), workingDirectory: FileManager.default.temporaryDirectory)
    let catalog = try await cli.plugins(includeAvailable: true)

    #expect(!catalog.available.isEmpty)
    #expect(try await !cli.marketplaces().isEmpty)
    _ = try await cli.backgroundSessions(includeCompleted: true)
  }
}
