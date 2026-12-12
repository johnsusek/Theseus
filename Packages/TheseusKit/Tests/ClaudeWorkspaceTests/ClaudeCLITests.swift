import ClaudeEngine
import Foundation
import Testing
@testable import ClaudeWorkspace

struct ClaudeCLITests {
  func makeCLI() throws -> ClaudeCLI {
    let script = try #require(Bundle.module.url(forResource: "fake_cli", withExtension: "py", subdirectory: "Fixtures"))
    return ClaudeCLI(installation: ClaudeInstallation(executable: script, searchPath: "/usr/bin:/bin"))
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
}
