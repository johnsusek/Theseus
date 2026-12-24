import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// A tool whose body runs on the main actor with its session. The session can close while the CLI still holds the tool.
@MainActor
package func hostTool(_ name: String, _ description: String, _ properties: [String: JSONValue] = [:], optional: Set<String> = [], asksPermission: Bool = false, for session: Session, _ body: @escaping @MainActor @Sendable (HostToolCall, Session) async throws -> HostToolResult) -> HostTool {
  let schema: JSONValue = ["type": "object", "properties": .object(properties), "required": .array(properties.keys.filter { !optional.contains($0) }.sorted().map(JSONValue.string))]

  return HostTool(name: name, description: description, inputSchema: schema, asksPermission: asksPermission) { [weak session] call in
    guard let session else { throw ToolFailure("The session has closed.") }
    return try await body(call, session)
  }
}
