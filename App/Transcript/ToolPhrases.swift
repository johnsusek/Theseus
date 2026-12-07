import ClaudeEngine
import Foundation

/// How a tool call reads as a finished row, as a running row, as a row that did not run, and in a group's summary sentence.
struct ToolPhrase: Equatable {
  let past: String
  let present: String
  /// A call that failed before it did anything, such as one that was denied.
  let failed: String
  /// One call in a summary. `%@` takes the call's target.
  let one: String
  /// Several calls in a summary. `%d` takes the count.
  let many: String

  init(_ past: String, _ present: String, _ failed: String, _ one: String, _ many: String) {
    self.past = past
    self.present = present
    self.failed = failed
    self.one = one
    self.many = many
  }
}

private let editPhrase = ToolPhrase("Edited", "Editing", "Could not edit", "edited a file", "edited %d files")
private let searchPhrase = ToolPhrase("Searched for", "Searching for", "Could not search for", "ran a search", "ran %d searches")
private let agentPhrase = ToolPhrase("Ran subagent", "Running subagent", "Could not run subagent", "ran a subagent", "ran %d subagents")
private let finishedPhrase = ToolPhrase("Finished a background subagent", "Finishing a background subagent", "Could not finish a background subagent", "finished a background subagent", "finished %d background subagents")
private let failedAgentPhrase = ToolPhrase("Background subagent failed", "Background subagent failing", "Background subagent failed", "a background subagent failed", "%d background subagents failed")
private let stoppedAgentPhrase = ToolPhrase("Background subagent stopped", "Background subagent stopping", "Background subagent stopped", "a background subagent stopped", "%d background subagents stopped")
private let skillPhrase = ToolPhrase("Ran skill", "Running skill", "Could not run skill", "ran skill", "ran skill %d times")
private let taskListPhrase = ToolPhrase("Checked the task list", "Checking the task list", "Could not check the task list", "checked the task list", "checked the task list %d times")

private let toolPhrases: [String: ToolPhrase] = [
  // A subagent's hand-back and its notice that it finished, as the parts of a group's summary.
  "SubagentMessage": ToolPhrase("Received a message", "Receiving a message", "Could not receive a message", "received a message", "received %d messages"),
  "SubagentFinished": finishedPhrase,
  "SubagentFailed": failedAgentPhrase,
  "SubagentStopped": stoppedAgentPhrase,
  "Read": ToolPhrase("Read", "Reading", "Could not read", "read a file", "read %d files"),
  "Write": ToolPhrase("Created", "Creating", "Could not create", "created a file", "created %d files"),
  "Edit": editPhrase,
  "MultiEdit": editPhrase,
  "NotebookEdit": editPhrase,
  "Bash": ToolPhrase("Ran", "Running", "Could not run", "ran a command", "ran %d commands"),
  "Grep": searchPhrase,
  "Glob": searchPhrase,
  "Agent": agentPhrase,
  "Task": agentPhrase,
  "WebFetch": ToolPhrase("Fetched", "Fetching", "Could not fetch", "fetched %@", "fetched %d pages"),
  "WebSearch": ToolPhrase("Searched the web for", "Searching the web for", "Could not search the web for", "searched the web", "ran %d web searches"),
  "TaskCreate": ToolPhrase("Added task", "Adding task", "Could not add task", "added a task", "added %d tasks"),
  "TaskUpdate": ToolPhrase("Updated a task", "Updating a task", "Could not update a task", "updated a task", "updated %d tasks"),
  "TaskList": taskListPhrase,
  "TaskGet": taskListPhrase,
  "TodoWrite": ToolPhrase("Updated the task list", "Updating the task list", "Could not update the task list", "updated the task list", "updated the task list %d times"),
  "Skill": skillPhrase,
  "ToolSearch": ToolPhrase("Loaded tools", "Loading tools", "Could not load tools", "loaded tools", "loaded tools %d times"),
  "EnterPlanMode": ToolPhrase("Entered plan mode", "Entering plan mode", "Could not enter plan mode", "entered plan mode", "entered plan mode %d times"),
  "ExitPlanMode": ToolPhrase("Proposed a plan", "Proposing a plan", "Proposed a plan", "proposed a plan", "proposed %d plans"),
  "AskUserQuestion": ToolPhrase("Asked a question", "Asking a question", "Could not ask a question", "asked a question", "asked %d questions"),
  "SendMessage": ToolPhrase("Sent a message", "Sending a message", "Could not send a message", "sent a message", "sent %d messages"),
  "Monitor": ToolPhrase("Started monitor", "Starting monitor", "Could not start monitor", "started a monitor", "started %d monitors"),
  "TaskOutput": ToolPhrase("Read task output", "Reading task output", "Could not read task output", "read task output", "read task output %d times"),
  "TaskStop": ToolPhrase("Stopped a task", "Stopping a task", "Could not stop a task", "stopped a task", "stopped %d tasks"),
  "mcp__visualize__read_me": ToolPhrase("Read widget guide", "Reading widget guide", "Could not read widget guide", "read widget guide", "read widget guide %d times"),
  "mcp__visualize__show_widget": ToolPhrase("Showed widget", "Showing widget", "Could not show widget", "showed a widget", "showed %d widgets"),
  "mcp__ccd_session__mark_chapter": ToolPhrase("Started chapter", "Starting chapter", "Could not start chapter", "started a chapter", "started %d chapters"),
  // The desktop app's tools for the sessions a session starts.
  "mcp__ccd_session__start_session": ToolPhrase("Started session", "Starting session", "Could not start session", "started a session", "started %d sessions"),
  "mcp__ccd_session_mgmt__list_events": ToolPhrase("Read session transcript", "Reading session transcript", "Could not read session transcript", "read session transcript", "read session transcript %d times"),
  "mcp__ccd_session_mgmt__get_session": ToolPhrase("Checked session", "Checking session", "Could not check session", "checked a session", "checked %d sessions"),
  "mcp__ccd_session_mgmt__list_sessions": ToolPhrase("Listed sessions", "Listing sessions", "Could not list sessions", "listed sessions", "listed sessions %d times"),
  "mcp__ccd_session_mgmt__search_session_transcripts": ToolPhrase("Searched sessions", "Searching sessions", "Could not search sessions", "searched sessions", "searched sessions %d times"),
  "mcp__ccd_session_mgmt__send_message": ToolPhrase("Sent a message to", "Sending a message to", "Could not send a message to", "sent a message to a session", "sent %d messages to sessions"),
  "mcp__ccd_session_mgmt__archive_session": ToolPhrase("Archived session", "Archiving session", "Could not archive session", "archived a session", "archived %d sessions"),
  "mcp__ccd_session_mgmt__unarchive_session": ToolPhrase("Restored session", "Restoring session", "Could not restore session", "restored a session", "restored %d sessions"),
  "mcp__ccd_session_mgmt__stop_session": ToolPhrase("Stopped session", "Stopping session", "Could not stop session", "stopped a session", "stopped %d sessions"),
  "mcp__ccd_session_mgmt__set_session_title": ToolPhrase("Renamed session", "Renaming session", "Could not rename session", "renamed a session", "renamed %d sessions"),
  "mcp__ccd_session_mgmt__set_session_model": ToolPhrase("Changed the model of", "Changing the model of", "Could not change the model of", "changed a session's model", "changed %d sessions' models"),
  "mcp__ccd_session_mgmt__set_session_effort": ToolPhrase("Changed the effort of", "Changing the effort of", "Could not change the effort of", "changed a session's effort", "changed %d sessions' effort"),
  "mcp__ccd_session_mgmt__set_session_permission_mode": ToolPhrase("Changed the permission mode of", "Changing the permission mode of", "Could not change the permission mode of", "changed a session's permission mode", "changed %d sessions' permission modes"),
  "mcp__ccd_session__spawn_task": ToolPhrase("Suggested task", "Suggesting task", "Could not suggest task", "suggested a task", "suggested %d tasks"),
  "mcp__ccd_session__hand_off_to_session": ToolPhrase("Handed off to session", "Handing off to session", "Could not hand off to session", "handed off to a session", "handed off %d times"),
  "mcp__ccd_sidebar__mark_completed": ToolPhrase("Marked session done", "Marking session done", "Could not mark session done", "marked a session done", "marked %d sessions done"),
  "mcp__ccd_sidebar__set_pinned": ToolPhrase("Changed pin of", "Changing pin of", "Could not change pin of", "changed a pin", "changed %d pins"),
  "mcp__ccd_sidebar__set_unread": ToolPhrase("Marked session unread", "Marking session unread", "Could not mark session unread", "marked a session unread", "marked %d sessions unread"),
  "mcp__session_info__list_sessions": ToolPhrase("Listed sessions", "Listing sessions", "Could not list sessions", "listed sessions", "listed sessions %d times"),
  "mcp__session_info__read_transcript": ToolPhrase("Read session transcript", "Reading session transcript", "Could not read session transcript", "read session transcript", "read session transcript %d times"),
  "mcp__ccd_host__open_in_editor": ToolPhrase("Opened in editor", "Opening in editor", "Could not open in editor", "opened %@ in an editor", "opened %d files in an editor"),
  "mcp__ccd_host__reveal_path": ToolPhrase("Revealed", "Revealing", "Could not reveal", "revealed %@", "revealed %d files"),
  "mcp__ccd_host__request_keep_awake": ToolPhrase("Kept the Mac awake", "Keeping the Mac awake", "Could not keep the Mac awake", "kept the Mac awake", "kept the Mac awake %d times"),
  "ListAgents": ToolPhrase("Listed agents", "Listing agents", "Could not list agents", "listed agents", "listed agents %d times"),
  "ScheduleWakeup": ToolPhrase("Scheduled a wakeup", "Scheduling a wakeup", "Could not schedule a wakeup", "scheduled a wakeup", "scheduled %d wakeups"),
  "ScheduleWakeup/stop": ToolPhrase("Ended the loop", "Ending the loop", "Could not end the loop", "ended the loop", "ended the loop %d times"),
  "StructuredOutput": ToolPhrase("Returned the result", "Returning the result", "Could not return the result", "returned the result", "returned the result %d times"),
  "SubagentHandback": ToolPhrase("Handed back", "Handing back", "Could not hand back", "handed back", "handed back %d times"),
  // The Artifact tools, by action.
  "Artifact/publish": ToolPhrase("Published artifact", "Publishing artifact", "Could not publish artifact", "published an artifact", "published %d artifacts"),
  "Artifact/read": ToolPhrase("Read artifact", "Reading artifact", "Could not read artifact", "read an artifact", "read %d artifacts"),
  "Artifact/list": ToolPhrase("Listed artifacts", "Listing artifacts", "Could not list artifacts", "listed artifacts", "listed artifacts %d times"),
  "Artifact/open": ToolPhrase("Opened artifact", "Opening artifact", "Could not open artifact", "opened an artifact", "opened %d artifacts"),
  "Artifact/delete": ToolPhrase("Deleted artifact", "Deleting artifact", "Could not delete artifact", "deleted an artifact", "deleted %d artifacts"),
  "Artifact/pin": ToolPhrase("Pinned artifact", "Pinning artifact", "Could not pin artifact", "pinned an artifact", "pinned %d artifacts"),
  "Artifact/unpin": ToolPhrase("Unpinned artifact", "Unpinning artifact", "Could not unpin artifact", "unpinned an artifact", "unpinned %d artifacts"),
  "Artifact/quickstart": ToolPhrase("Read artifact types", "Reading artifact types", "Could not read artifact types", "read artifact types", "read artifact types %d times"),
  "ArtifactData/read": ToolPhrase("Read artifact data", "Reading artifact data", "Could not read artifact data", "read artifact data", "read artifact data %d times"),
  "ArtifactData/write": ToolPhrase("Saved artifact data", "Saving artifact data", "Could not save artifact data", "saved artifact data", "saved artifact data %d times"),
  // Theseus's own tools.
  "mcp__theseus__show_file": ToolPhrase("Showed", "Showing", "Could not show", "showed %@", "showed %d files"),
  "mcp__theseus__reveal_in_finder": ToolPhrase("Revealed", "Revealing", "Could not reveal", "revealed %@", "revealed %d files"),
  "mcp__theseus__open_file": ToolPhrase("Opened", "Opening", "Could not open", "opened %@", "opened %d files"),
  "mcp__theseus__notify": ToolPhrase("Sent a notification", "Sending a notification", "Could not send a notification", "sent a notification", "sent %d notifications"),
  "mcp__theseus__viewer_item": ToolPhrase("Checked the Viewer", "Checking the Viewer", "Could not check the Viewer", "checked the Viewer", "checked the Viewer %d times"),
  "mcp__theseus__set_model": ToolPhrase("Switched model to", "Switching model to", "Could not switch model to", "switched model", "switched model %d times"),
  "mcp__theseus__set_effort": ToolPhrase("Changed effort to", "Changing effort to", "Could not change effort to", "changed effort", "changed effort %d times"),
  "mcp__theseus__set_permission_mode": ToolPhrase("Asked to switch to", "Asking to switch to", "Could not switch to", "asked to switch permission mode", "asked to switch permission mode %d times"),
  "mcp__theseus__keep_awake": ToolPhrase("Kept the Mac awake", "Keeping the Mac awake", "Could not keep the Mac awake", "kept the Mac awake", "kept the Mac awake %d times"),
  "mcp__theseus__set_title": ToolPhrase("Renamed conversation", "Renaming conversation", "Could not rename conversation", "renamed the conversation", "renamed the conversation %d times")
]

/// The desktop app's browser tools, keyed by tool name, or by name and action for its `computer` tool.
private let browser = "mcp__Claude_Browser__"
private let clickPhrase = ToolPhrase("Clicked", "Clicking", "Could not click", "clicked", "clicked")
private let readPagePhrase = ToolPhrase("Read page", "Reading page", "Could not read page", "read page", "read page")

private let browserPhrases: [String: ToolPhrase] = [
  "preview_start": ToolPhrase("Started preview", "Starting preview", "Could not start preview", "started preview", "started %d previews"),
  "preview_stop": ToolPhrase("Stopped preview", "Stopping preview", "Could not stop preview", "stopped preview", "stopped %d previews"),
  "preview_list": ToolPhrase("Listed previews", "Listing previews", "Could not list previews", "listed previews", "listed previews"),
  "preview_logs": ToolPhrase("Read preview log", "Reading preview log", "Could not read preview log", "read preview log", "read preview log"),
  "read_console_messages": ToolPhrase("Read console", "Reading console", "Could not read console", "read console", "read console"),
  "read_network_requests": ToolPhrase("Read requests", "Reading requests", "Could not read requests", "read requests", "read requests"),
  "tabs_context": ToolPhrase("Listed tabs", "Listing tabs", "Could not list tabs", "listed tabs", "listed tabs"),
  "tabs_create": ToolPhrase("Opened tab", "Opening tab", "Could not open tab", "opened tab", "opened %d tabs"),
  "tabs_select": ToolPhrase("Switched tab", "Switching tab", "Could not switch tab", "switched tab", "switched tab"),
  "tabs_close": ToolPhrase("Closed tab", "Closing tab", "Could not close tab", "closed tab", "closed %d tabs"),
  "navigate": ToolPhrase("Opened page", "Opening page", "Could not open page", "opened page", "opened %d pages"),
  "resize_window": ToolPhrase("Set viewport", "Setting viewport", "Could not set viewport", "set viewport", "set viewport"),
  "file_upload": ToolPhrase("Uploaded files", "Uploading files", "Could not upload files", "uploaded files", "uploaded files"),
  "javascript_tool": ToolPhrase("Ran page script", "Running page script", "Could not run page script", "ran page script", "ran %d page scripts"),
  "find": ToolPhrase("Found", "Finding", "Could not find", "found", "found"),
  "read_page": readPagePhrase,
  "get_page_text": readPagePhrase,
  "form_input": ToolPhrase("Filled form", "Filling form", "Could not fill form", "filled form", "filled form"),
  "computer/screenshot": ToolPhrase("Captured page", "Capturing page", "Could not capture page", "captured page", "captured page"),
  "computer/zoom": ToolPhrase("Captured page", "Capturing page", "Could not capture page", "captured page", "captured page"),
  "computer/left_click": clickPhrase,
  "computer/right_click": clickPhrase,
  "computer/double_click": clickPhrase,
  "computer/triple_click": clickPhrase,
  "computer/type": ToolPhrase("Typed", "Typing", "Could not type", "typed", "typed"),
  "computer/key": ToolPhrase("Pressed key", "Pressing key", "Could not press key", "pressed key", "pressed keys"),
  "computer/scroll": ToolPhrase("Scrolled", "Scrolling", "Could not scroll", "scrolled", "scrolled"),
  "computer/scroll_to": ToolPhrase("Scrolled", "Scrolling", "Could not scroll", "scrolled", "scrolled"),
  "computer/left_click_drag": ToolPhrase("Dragged", "Dragging", "Could not drag", "dragged", "dragged"),
  "computer/hover": ToolPhrase("Hovered", "Hovering", "Could not hover", "hovered", "hovered"),
  "computer/wait": ToolPhrase("Waited", "Waiting", "Could not wait", "waited", "waited")
]

private let fileTools: Set<String> = ["Read", "Write", "Edit", "MultiEdit", "NotebookEdit"]

/// A tool without a phrase of its own reads "Used <name>".
func toolPhrase(for name: String) -> ToolPhrase {
  if let phrase = toolPhrases[name] ?? (name.hasPrefix(browser) ? browserPhrases[String(name.dropFirst(browser.count))] : nil) { return phrase }

  let display = toolDisplayName(name)
  return ToolPhrase("Used \(display)", "Using \(display)", "Could not use \(display)", "used \(display)", "used \(display) %d times")
}

/// The names a call's phrases are looked up by: its own, a browser `computer` call's with its action, or one per action of a browser batch.
func phraseNames(_ name: String, input: JSONValue) -> [String] {
  if name == browser + "browser_batch" {
    let names = (input["actions"]?.array ?? []).flatMap { phraseNames(browser + ($0["name"]?.string ?? ""), input: $0["input"] ?? [:]) }
    return names.isEmpty ? [name] : names
  }

  if name == browser + "computer", let action = input["action"]?.string { return [name + "/" + action] }

  switch name {
  case "Artifact":
    let action = name + "/" + (input["action"]?.string ?? "publish")
    return [toolPhrases[action] == nil ? name : action]
  case "ArtifactData":
    return [["get", "list", "query"].contains(input["action"]?.string) ? "ArtifactData/read" : "ArtifactData/write"]
  case "ScheduleWakeup":
    return [input["stop"]?.bool == true ? "ScheduleWakeup/stop" : name]
  default:
    return [name]
  }
}

/// `mcp__SafariPilot__get_page_text` reads "SafariPilot get page text". A server named by a UUID is left out.
func toolDisplayName(_ name: String) -> String {
  guard name.hasPrefix("mcp__") else { return name }

  let parts = name.dropFirst(5).components(separatedBy: "__")
  guard parts.count > 1 else { return parts[0].replacingOccurrences(of: "_", with: " ") }

  let tool = parts.dropFirst().joined(separator: " ").replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")

  if UUID(uuidString: parts[0]) != nil { return tool }

  return parts[0].replacingOccurrences(of: "_", with: " ") + " " + tool
}

/// The file a file tool works on.
func toolPath(_ name: String, input: JSONValue) -> String? {
  guard fileTools.contains(name) else { return nil }

  return input["file_path"]?.string ?? input["notebook_path"]?.string
}

/// What follows the verb in a tool row: a file name, a command cut to one line, a pattern.
func toolTarget(_ name: String, input: JSONValue) -> String {
  if let path = toolPath(name, input: input) { return URL(filePath: path).lastPathComponent }

  switch name {
  case "Bash": return commandLine(input["command"]?.string ?? "")
  case "Grep", "Glob": return oneLine(input["pattern"]?.string ?? "", limit: 60)
  case "Agent", "Task", "Monitor": return oneLine(input["description"]?.string ?? "", limit: 80)
  case "WebFetch": return input["url"]?.string.flatMap { URL(string: $0)?.host() } ?? oneLine(input["url"]?.string ?? "", limit: 60)
  case "WebSearch": return oneLine(input["query"]?.string ?? "", limit: 60)
  case "TaskCreate": return oneLine(input["subject"]?.string ?? "", limit: 60)
  case "Skill": return input["skill"]?.string ?? ""
  case "mcp__ccd_session__start_session", "mcp__ccd_session__mark_chapter", "mcp__ccd_session__spawn_task", "mcp__ccd_session__hand_off_to_session": return oneLine(input["title"]?.string ?? "", limit: 80)
  case "mcp__visualize__show_widget": return (input["title"]?.string ?? "").replacingOccurrences(of: "_", with: " ")
  case "mcp__theseus__show_file", "mcp__theseus__reveal_in_finder", "mcp__theseus__open_file", "mcp__ccd_host__open_in_editor", "mcp__ccd_host__reveal_path": return (input["path"]?.string ?? input["file_path"]?.string).map { URL(filePath: $0).lastPathComponent } ?? ""
  case "mcp__theseus__set_model": return input["model"]?.string ?? ""
  case "mcp__theseus__set_effort": return input["level"]?.string ?? ""
  case "mcp__theseus__set_permission_mode": return input["mode"]?.string ?? ""
  case "mcp__theseus__set_title": return oneLine(input["title"]?.string ?? "", limit: 80)
  case "Artifact": return oneLine(input["title"]?.string ?? input["file_path"]?.string.map { URL(filePath: $0).lastPathComponent } ?? "", limit: 60)
  // "select:mcp__ccd_session_mgmt__get_session" reads "ccd session mgmt: get session".
  case "ToolSearch":
    guard let query = input["query"]?.string, query.hasPrefix("select:") else { return oneLine(input["query"]?.string ?? "", limit: 60) }

    return query.dropFirst(7).split(separator: ",").map { name in
      let display = toolDisplayName(String(name))
      let parts = name.dropFirst(5).components(separatedBy: "__")
      guard name.hasPrefix("mcp__"), parts.count > 1, UUID(uuidString: parts[0]) == nil else { return display }

      let server = parts[0].replacingOccurrences(of: "_", with: " ")
      return server + ":" + display.dropFirst(server.count)
    }.joined(separator: ", ")
  case browser + "preview_start": return input["name"]?.string ?? ""
  default: return ""
  }
}

/// A command's first line past any leading `cd`, with an ellipsis when more lines follow. The row cuts it to the column's width.
func commandLine(_ command: String) -> String {
  var rest = command.trimmingCharacters(in: .whitespacesAndNewlines)

  while rest.hasPrefix("cd "), let range = rest.range(of: "&&") { rest = rest[range.upperBound...].trimmingCharacters(in: .whitespaces) }

  let line = String(rest.prefix { !$0.isNewline })
  return line.count < rest.count ? line + " \u{2026}" : line
}

/// A running call as a sentence: "Reading TerminalView.swift", or a command's description as written: "List the project folder".
func toolActivity(_ name: String, input: JSONValue) -> String {
  if name == "Bash", let description = input["description"]?.string, !description.isEmpty { return description }

  return [toolPhrase(for: name).present, toolTarget(name, input: input)].filter { !$0.isEmpty }.joined(separator: " ")
}

/// The first line of `text`, with the middle cut out when it is longer than `limit`.
func oneLine(_ text: String, limit: Int) -> String {
  let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
  let line = String(trimmed.prefix { !$0.isNewline })
  let continues = line.count < trimmed.count
  guard line.count > limit else { return continues ? line + " \u{2026}" : line }

  let head = line.prefix(limit * 2 / 3)
  let tail = line.suffix(limit - head.count - 1)
  return "\(head)\u{2026}\(tail)"
}

/// A prompt or reply as a tooltip shows it: its start, cut with an ellipsis after `limit` characters, so a long one does not cover the window.
func tooltipText(_ text: String, limit: Int = 200) -> String {
  guard text.count > limit else { return text }

  return text.prefix(limit - 1).trimmingCharacters(in: .whitespacesAndNewlines) + "\u{2026}"
}

/// A run of calls as one sentence: "Read 2 files, ran a command", with skills and ended background subagents last. File tools count the files they touched, given as paths.
/// When every file call touched the same file, the summary names it: "ran a command, created BRIEF.md".
func toolSummary(_ calls: [(name: String, target: String)]) -> String {
  let files = Set(calls.filter { fileTools.contains($0.name) }.map(\.target))
  var phrases: [ToolPhrase] = []

  for call in calls where !phrases.contains(toolPhrase(for: call.name)) { phrases.append(toolPhrase(for: call.name)) }

  let last = [skillPhrase, finishedPhrase, failedAgentPhrase, stoppedAgentPhrase]
  phrases = phrases.filter { !last.contains($0) } + last.filter { phrases.contains($0) }

  let text = phrases.map { phrase in
    let matching = calls.filter { toolPhrase(for: $0.name) == phrase }
    let isFile = fileTools.contains(matching[0].name)
    let count = isFile ? Set(matching.map(\.target)).count : matching.count
    let target = isFile ? (matching[0].target as NSString).lastPathComponent : matching[0].target
    let one = isFile && files.count == 1 && !target.isEmpty ? phrase.past.lowercased() + " " + target : phrase.one.replacingOccurrences(of: "%@", with: target)

    return count > 1 ? String(format: phrase.many, count) : one
  }.joined(separator: ", ")

  return text.prefix(1).uppercased() + text.dropFirst()
}

/// A tool's input as indented JSON with its keys in a stable order. Empty for an input with no fields.
func readableJSON(_ input: JSONValue) -> String {
  guard case .object(let fields) = input, !fields.isEmpty else { return "" }

  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  return (try? encoder.encode(input)).map { String(decoding: $0, as: UTF8.self) } ?? ""
}
