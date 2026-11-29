import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// The `theseus` server's tools for the project controls the agent keeps for the user.
@MainActor
enum ControlTools {
  static func tools(for session: Session, app: AppDelegate) -> [HostTool] {
    let controls = app.controls
    let existing = controls.project(session.workingDirectory).controls.map { "\($0.id) (`\($0.command)`)" }
    let param: JSONValue = ["type": "object", "properties": ["name": ["type": "string"], "title": ["type": "string"], "type": ["type": "string", "enum": ["enum", "bool", "string", "path"]], "options": ["type": "array", "items": ["type": "string"], "description": "enum: the choices."], "default": ["type": "string", "description": "The starting value; a bool's is true or false, off when left out."], "text": ["type": "string", "description": "bool: the command text inserted while it is on, such as --clean."]], "required": ["name", "type"]]
    let definition: [String: JSONValue] = [
      "id": ["type": "string", "description": "A lowercase slug, such as build or dev-server."],
      "title": ["type": "string", "description": "The label, such as Build or Dev Server."],
      "kind": ["type": "string", "enum": ["button", "toggle"], "description": "button for a task that finishes, toggle for one that runs until stopped, such as a server."],
      "command": ["type": "string", "description": "Run with zsh from the project folder. {name} inserts a param's value, which Theseus shell-quotes, so write it outside quotes."],
      "directory": ["type": "string", "description": "Where to run, relative to the project."],
      "symbol": ["type": "string", "description": "An SF Symbol name."],
      "group": ["type": "string", "description": "The section it is listed under."],
      "help": ["type": "string", "description": "One sentence on what it does."],
      "url": ["type": "string", "description": "toggle: the page the running server serves."],
      "params": ["type": "array", "items": param]
    ]

    return [
      // An invalid definition is denied before the user sees a card, with the same problems the call would return.
      hostTool("set_control", "Adds or replaces a project control, a button or toggle in Theseus that runs a shell command for the user, with a param for each of the command's flags.", definition, optional: ["directory", "symbol", "group", "help", "url", "params"], asksPermission: true, check: { _ = try ControlFile.control(from: JSONEncoder().encode($0)) }, for: session) { call, session in
        let control = try ControlFile.control(from: JSONEncoder().encode(call.arguments))
        let project = controls.project(session.workingDirectory)
        // Only a card the user answered approves the command; auto mode's classifier and allow rules do not.
        try project.set(control, approved: call.wasAllowed)
        return project.isApproved(control) ? "Saved \(control.title); the user can run it from Theseus." : "Saved \(control.title); it waits for the user's approval in Theseus before it runs."
      },
      hostTool("remove_control", "Removes a project control.", ["id": ["type": "string"]], for: session) { call, session in
        let id = try call.string("id")
        try controls.project(session.workingDirectory).remove(id)
        return "Removed \(id)."
      },
      hostTool("run_control", "Runs a project control as the user would from Theseus, a button to its end or a toggle started or stopped; \(existing.isEmpty ? "this project has none yet" : "this project has " + existing.formatted(.list(type: .and))).", ["id": ["type": "string"], "action": ["type": "string", "enum": ["run", "start", "stop"], "description": "run for a button, start or stop for a toggle."], "params": ["type": "object", "description": "Values by param name; a bool takes true or false. Defaults fill the rest."]], optional: ["params"], for: session) { call, session in
        let project = controls.project(session.workingDirectory)
        let control = try project.control(try call.string("id"))
        let action = try call.string("action")
        let values = try (call.arguments["params"]?.object ?? [:]).mapValues { value in
          guard let text = value.string ?? value.bool.map(String.init) ?? value.int.map(String.init) else { throw ToolFailure("Param values are strings, or true or false for a bool.") }
          return text
        }

        switch (action, control.kind) {
        case ("run", .button):
          try await project.start(control.id, values: values, forAgent: true)
          return try await result(of: control, in: project, waiting: .seconds(600))
        case ("start", .toggle):
          try await project.start(control.id, values: values, forAgent: true)
          return try await result(of: control, in: project, waiting: .seconds(2))
        case ("stop", .toggle):
          guard project.runs[control.id]?.isRunning == true else { throw ToolFailure("\(control.title) is not running.") }

          project.stop(control.id)
          return try await result(of: control, in: project, waiting: .seconds(5))
        case ("run", .toggle):
          throw ToolFailure("\(control.id) is a toggle, so its action is start or stop.")
        default:
          throw ToolFailure("\(control.id) is a button, so its action is run.")
        }
      }
    ]
  }

  /// The run's output once it ends, as a failure when it failed; a run still going after `waiting` reports what it printed so far.
  private static func result(of control: Control, in project: ProjectControls, waiting: Duration) async throws -> HostToolResult {
    guard let run = await project.wait(for: control.id, limit: waiting) else { throw ToolFailure("\(control.title) did not start.") }

    let output = project.output(of: run, lines: 40)
    let log = "Log: \(run.log.path)"

    guard case .finished(let code, _) = run.state else {
      let address = control.url.map { " at \($0)" } ?? ""
      return HostToolResult(["\(control.title) is running\(address).", output, log].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    let text = [run.wasStopped ? "\(control.title) stopped." : "", output, log].filter { !$0.isEmpty }.joined(separator: "\n")
    guard code == 0 || run.wasStopped else { throw ToolFailure(text) }

    return HostToolResult(text)
  }
}
