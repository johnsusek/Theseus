import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Testing
import TheseusCore

struct CustomModelLaunchTests {
  let modelId = "qwen/qwen3.8-27b"

  /// The options `Workspace.launchOptions` builds for a Claude conversation before a custom model replaces them.
  var claudeOptions: SessionOptions {
    var options = SessionOptions(workingDirectory: URL(filePath: "/tmp/repo"))
    options.environment["CLAUDE_CODE_ENTRYPOINT"] = "claude-desktop"
    options.model = "opus"
    options.effort = "high"
    options.appendSystemPrompt = "Extra"
    options.promptSuggestions = true
    options.agentProgressSummaries = true
    return options
  }

  func settings(_ options: SessionOptions) throws -> [String: Any] {
    let text = try #require(options.settings)
    return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  }

  func server(auth: ModelServer.Auth = .apiKey, contextTokens: Int? = nil, outputTokens: Int? = nil, lean: Bool = true) throws -> ModelServer {
    ModelServer(name: "LM Studio", baseURL: try #require(URL(string: "http://192.168.0.224:1234")), auth: auth, contextTokens: contextTokens, outputTokens: outputTokens, lean: lean)
  }

  @Test func leanLaunchRedirectsTheCLIAndDropsTheExtras() throws {
    var options = claudeOptions
    try CustomModelLaunch.apply(to: &options, server: server(), model: ServerModel(id: modelId, contextTokens: 32_768), modelId: modelId, apiKey: nil)

    let json = try settings(options)
    let env = try #require(json["env"] as? [String: String])
    #expect(env == [
      "ANTHROPIC_BASE_URL": "http://192.168.0.224:1234",
      "ANTHROPIC_MODEL": modelId,
      "ANTHROPIC_DEFAULT_OPUS_MODEL": modelId,
      "ANTHROPIC_DEFAULT_SONNET_MODEL": modelId,
      "ANTHROPIC_DEFAULT_HAIKU_MODEL": modelId,
      "CLAUDE_CODE_SUBAGENT_MODEL": modelId,
      "CLAUDE_CODE_MAX_CONTEXT_TOKENS": "32768",
      "CLAUDE_CODE_ATTRIBUTION_HEADER": "0",
      "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
      "CLAUDE_CODE_EFFORT_LEVEL": "auto",
      "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "8192",
      "API_TIMEOUT_MS": "300000",
      "CLAUDE_CODE_MAX_RETRIES": "2"
    ])
    #expect(json["alwaysThinkingEnabled"] as? Bool == false)
    #expect(try #require(options.settings).contains("http://192.168.0.224:1234"))

    #expect(options.model == modelId)
    #expect(options.effort == nil)
    #expect(options.environment == ["ANTHROPIC_API_KEY": "local", "CLAUDE_CODE_SIMPLE": "1"])
    #expect(!options.promptSuggestions && !options.agentProgressSummaries)
    #expect(options.appendSystemPrompt == nil)
  }

  @Test func fullLaunchKeepsTheExtrasButNotTheDesktopEntrypoint() throws {
    var options = claudeOptions
    try CustomModelLaunch.apply(to: &options, server: server(contextTokens: 200_000, outputTokens: 16_000, lean: false), model: nil, modelId: modelId, apiKey: "secret")

    let env = try #require(try settings(options)["env"] as? [String: String])
    #expect(env["CLAUDE_CODE_MAX_CONTEXT_TOKENS"] == "200000")
    #expect(env["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] == "16000")
    #expect(options.environment == ["ANTHROPIC_API_KEY": "secret"])
    #expect(options.promptSuggestions && options.agentProgressSummaries)
    #expect(options.appendSystemPrompt == "Extra")
  }

  @Test func modelContextWinsOverTheServers() throws {
    var options = claudeOptions
    try CustomModelLaunch.apply(to: &options, server: server(contextTokens: 8_192), model: ServerModel(id: modelId, contextTokens: 32_768), modelId: modelId, apiKey: nil)

    let env = try #require(try settings(options)["env"] as? [String: String])
    #expect(env["CLAUDE_CODE_MAX_CONTEXT_TOKENS"] == "32768")
  }

  @Test func outputDefaultsToAQuarterOfTheContextUpToTheCLIDefault() throws {
    var small = claudeOptions
    var large = claudeOptions
    try CustomModelLaunch.apply(to: &small, server: server(contextTokens: 32_768), model: nil, modelId: modelId, apiKey: nil)
    try CustomModelLaunch.apply(to: &large, server: server(contextTokens: 262_144), model: nil, modelId: modelId, apiKey: nil)

    #expect((try settings(small)["env"] as? [String: String])?["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] == "8192")
    #expect((try settings(large)["env"] as? [String: String])?["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] == "32000")
  }

  @Test func bearerKeyGoesInTheAuthTokenAndBlanksTheAPIKey() throws {
    var options = claudeOptions
    try CustomModelLaunch.apply(to: &options, server: server(auth: .bearer, contextTokens: 200_000), model: nil, modelId: modelId, apiKey: "sk-or-secret")

    #expect(options.environment["ANTHROPIC_AUTH_TOKEN"] == "sk-or-secret")
    #expect(options.environment["ANTHROPIC_API_KEY"] == "")
  }

  @Test func keyStaysOutOfTheSettingsArgument() throws {
    var options = claudeOptions
    try CustomModelLaunch.apply(to: &options, server: server(contextTokens: 200_000), model: nil, modelId: modelId, apiKey: "sk-secret")

    #expect(try !#require(options.settings).contains("sk-secret"))
  }

  @Test func noContextAnywhereFails() throws {
    var options = claudeOptions
    #expect(throws: CustomModelLaunch.Failure.contextMissing(server: "LM Studio")) {
      try CustomModelLaunch.apply(to: &options, server: server(), model: ServerModel(id: modelId), modelId: modelId, apiKey: nil)
    }
  }
}
