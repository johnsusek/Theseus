import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import ToolPages

extension LibraryTools {
  /// A host tool that acts on an applet, whose result opens with what changed in the applets the session watches.
  static func appletTool(_ name: String, _ description: String, _ properties: [String: JSONValue], optional: Set<String> = [], asksPermission: Bool = false, for session: Session, services: AppServices, _ body: @escaping @MainActor @Sendable (HostToolCall, Session, AppServices) async throws -> HostToolResult) -> HostTool {
    hostTool(name, description, properties, optional: optional, asksPermission: asksPermission, for: session) { [weak services] call, session in
      guard let services else { throw ToolFailure("Theseus is quitting.") }

      return try await services.applets.watchers.reporting(to: session) { try await body(call, session, services) }
    }
  }

  /// The host tool that lists, starts and stops the session's applet watches.
  static func watchTool(for session: Session, services: AppServices) -> HostTool {
    appletTool("watch_applet", "Lists the applets this conversation watches, or starts or stops watching one. show_applet, send_to_applet, edit_applet and the tab tools start a watch themselves. What the user changes in a watched applet starts no turn: the next applet tool result opens with a line naming the changed data files. Text the user sends from it with the applet's sendToClaude starts a turn here once the conversation is idle, and after the user stops a turn it waits for their next message.", ["applet": ["type": "string", "description": "The applet's folder, absolute or relative to the working directory; lists the watches when left out."], "on": ["type": "boolean", "description": "false stops the watch; true when left out."]], optional: ["applet", "on"], for: session, services: services) { call, session, services in
      let runtime = services.applets

      guard let path = call.arguments["applet"]?.string else {
        // Nothing but the id of a folder the user has not vouched for reaches the reply.
        let lines = runtime.watchers.folders(watchedBy: session).map { folder in
          runtime.trust.isVouched(folder) ? "- \(runtime.name(of: folder)) at \(folder.path)" : "- Applet \(Library.Item.id(for: folder)), silent until the user lets you read it"
        }

        return HostToolResult(lines.isEmpty ? "This conversation watches no applet." : "This conversation watches:\n" + lines.joined(separator: "\n"))
      }

      let folder = FilePaths.resolve(path, in: session.workingDirectory)
      let id = Library.Item.id(for: folder)

      if call.arguments["on"]?.bool == false { return runtime.watchers.stop(folder, by: session) ? "Stopped watching applet \(id)." : "This conversation was not watching applet \(id)." }

      guard Library.Item.isApplet(folder) else { throw ToolFailure("\(folder.path) holds no applet.") }
      guard runtime.trust.isVouched(folder) else { throw ToolFailure("Applet \(id) can be watched once the user lets you read and control it.") }

      guard runtime.watchers.start(folder, by: session) else { throw ToolFailure("Applet \(id) is outside this conversation's project.") }

      return "Watching \(runtime.name(of: folder))."
    }
  }
}
