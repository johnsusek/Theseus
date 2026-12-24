import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import ToolPages

/// The browser server of a Theseus session, whose tools drive the pages in its Viewer.
extension BrowserTools {
  static func server(for session: Session, services: AppServices) -> HostServer {
    let toolbox = BrowserToolbox(session: session, services: services)
    let tools = Tool.allCases.map { tool($0.rawValue, definition(for: $0), for: session, services: services, toolbox: toolbox) }

    return HostServer(name: serverName, instructions: instructions, tools: PreviewTools.tools(for: session, services: services, toolbox: toolbox) + tools)
  }

  /// A tool of this server, which `toolbox` runs as it runs each step of a browser_batch.
  static func tool(_ name: String, _ definition: Definition, for session: Session, services: AppServices, toolbox: BrowserToolbox) -> HostTool {
    hostTool(name, definition.description, definition.properties, optional: definition.optional, for: session) { call, session in
      // The CLI runs this server's calls without asking, so a call that reaches a file outside the project and its added folders asks here.
      if !BrowserFileAccess.outsideFiles(name, call.arguments, project: session.workingDirectory, folders: services.workspace.addedFolders(for: session.workingDirectory)).isEmpty {
        guard let live = session.live else { throw ToolFailure("The session has closed.") }

        let request = PermissionRequest(toolName: "mcp__\(serverName)__\(name)", input: call.arguments, toolUseId: call.toolUseId)

        if case .deny(let message, _) = await live.ask(request) { throw ToolFailure(message) }
      }

      return try await toolbox.run(name, call.arguments)
    }
  }
}
