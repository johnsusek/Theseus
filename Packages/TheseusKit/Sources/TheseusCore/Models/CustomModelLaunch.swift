import ClaudeEngine
import ClaudeWorkspace
import Foundation

extension CustomModelLaunch {
  /// Overwrites the Claude launch in `options` to run `modelId` on `server`, using `model`, its cached list entry, for the context size.
  public static func apply(to options: inout SessionOptions, server: ModelServer, model: ServerModel?, modelId: String, apiKey: String?) throws {
    guard let context = model?.contextTokens ?? server.contextTokens else { throw Failure.contextMissing(server: server.name) }

    var env = [
      "ANTHROPIC_BASE_URL": server.baseURL.absoluteString,
      "CLAUDE_CODE_MAX_CONTEXT_TOKENS": String(context),
      "CLAUDE_CODE_ATTRIBUTION_HEADER": "0",
      "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
      // Overrides the user's `effortLevel`, which the CLI would otherwise send as `output_config.effort`.
      "CLAUDE_CODE_EFFORT_LEVEL": "auto",
      // The CLI reserves 32,000 output tokens by default, which leaves a 32K window too small to hold a turn, so it compacts before every one.
      "CLAUDE_CODE_MAX_OUTPUT_TOKENS": String(server.outputTokens ?? min(32_000, context / 4)),
      // A slow local server may answer, but a dead one fails within minutes instead of retrying silently.
      "API_TIMEOUT_MS": "300000",
      "CLAUDE_CODE_MAX_RETRIES": "2"
    ]

    for name in ["ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", "CLAUDE_CODE_SUBAGENT_MODEL"] { env[name] = modelId }

    // `--settings` outranks the user's settings.json, where `env` in project settings does not redirect the CLI.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    options.settings = String(decoding: try encoder.encode(Settings(env: env)), as: UTF8.self)

    // The key stays out of `--settings`, which is argv and visible to every user in `ps`.
    switch server.auth {
    case .apiKey:
      options.environment["ANTHROPIC_API_KEY"] = apiKey.flatMap { $0.isEmpty ? nil : $0 } ?? "local"
    case .bearer:
      options.environment["ANTHROPIC_AUTH_TOKEN"] = apiKey ?? ""
      options.environment["ANTHROPIC_API_KEY"] = ""
    }

    // Auto mode's safety check runs on Claude, which `ANTHROPIC_BASE_URL` points away from, so the CLI would refuse every call needing it.
    if options.permissionMode == .auto { options.permissionMode = .default }

    // With the desktop entrypoint the CLI sends the claude.ai login's OAuth token to the server in place of the key above.
    options.environment["CLAUDE_CODE_ENTRYPOINT"] = nil
    options.model = modelId
    options.effort = nil
    guard server.lean else { return }

    options.environment["CLAUDE_CODE_SIMPLE"] = "1"
    options.promptSuggestions = false
    options.agentProgressSummaries = false
    options.appendSystemPrompt = nil
  }

  private struct Settings: Encodable {
    let env: [String: String]
    let alwaysThinkingEnabled = false
  }
}

extension ModelServerCatalog: CustomModelSource {
  /// Sets `options` to launch on the server and model `ref` names. Throws when the list or that server's cached models did not
  /// read, or the server is gone.
  public func apply(_ ref: CustomModelRef, to options: inout SessionOptions) throws {
    rereadIfUnreadable()
    guard let server = server(ref.serverId) else { throw serversError ?? CustomModelLaunch.Failure.serverMissing(ref) }

    if let error = cacheErrors[server.id] { throw error }

    try CustomModelLaunch.apply(to: &options, server: server, model: models[server.id]?.first { $0.id == ref.modelId }, modelId: ref.modelId, apiKey: apiKey(for: server.id))
  }

  /// The one server whose fetched models have `modelId`. Several such servers throw, since the conversation could be on any of them,
  /// and so does a server whose cached models did not read, since it could be one of them.
  public func match(modelId: String) throws -> CustomModelRef? {
    rereadIfUnreadable()

    if let serversError { throw serversError }

    if let error = servers.lazy.compactMap({ self.cacheErrors[$0.id] }).first { throw error }

    let listing = servers.filter { models[$0.id]?.contains { $0.id == modelId } == true }
    guard listing.count < 2 else { throw CustomModelLaunch.Failure.modelAmbiguous(modelId) }

    return listing.first.map { CustomModelRef(serverId: $0.id, modelId: modelId) }
  }
}
