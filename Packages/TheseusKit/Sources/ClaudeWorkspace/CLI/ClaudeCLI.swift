import ClaudeEngine
import Foundation

/// A one-shot structured query through the Claude Code CLI.
public struct ClaudeCLI: Sendable {
  private let installation: ClaudeInstallation

  public init(installation: ClaudeInstallation) {
    self.installation = installation
  }

  /// Asks `model` one question headlessly with no tools, MCP servers, settings, slash commands or saved session, and decodes
  /// its answer against `schema`. Runs in a temporary folder so the CLI does not load the project's CLAUDE.md.
  public func query<Answer: Decodable>(_ prompt: String, system: String, schema: JSONValue, as type: Answer.Type, model: String = "haiku") async throws -> Answer {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ClaudeEngineQuery", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let schemaText = String(decoding: try schema.encoded(), as: UTF8.self)
    let arguments = ["-p", "--model", model, "--tools", "", "--output-format", "json", "--json-schema", schemaText, "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands", "--setting-sources", "", "--system-prompt", system]
    let output = try await runCommand(installation.executable, arguments, in: folder, environment: ["PATH": installation.searchPath], input: prompt)
    let result: JSONValue

    do {
      result = try JSONValue(parsing: Data(output.utf8))
    } catch {
      throw EngineError.invalidResponse("claude -p: \(error)")
    }

    guard result["is_error"] != true, let answer = result["structured_output"], answer != .null else {
      throw EngineError.invalidResponse("claude -p: \(result["result"]?.string ?? result["subtype"]?.string ?? "no structured output")")
    }

    return try answer.decode(type)
  }
}
