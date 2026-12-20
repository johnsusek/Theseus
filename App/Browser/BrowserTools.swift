import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// The tools that drive the Viewer's pages, served under the names the Claude desktop app gives its own browser's, which the model
/// has used before and `ToolPhrases` already words. A tab is a page that is loaded now.
@MainActor
enum BrowserTools {
  static let serverName = "Claude_Browser"

  static let instructions = """
    Theseus has a browser of its own in its Viewer: the panel at the right of the conversation window, or a window when the user detaches it. It is apart from the user's Safari and keeps its own logins. Use it to show the user a page, to preview this project's dev servers, and to check web work you did.
    - preview_start with a name runs that configuration from .claude/launch.json, waits for it to answer and opens it. The file reads {"version": "0.0.1", "configurations": [{"name": "dev", "runtimeExecutable": "npm", "runtimeArgs": ["run", "dev"], "port": 5173}]}; write it when the project has none. A configuration may also set cwd, env, url (to attach to a server already running) and autoPort (false to fail when the port is taken instead of moving to a free one). Start dev servers this way and not with Bash, so they show in the Viewer and in Project > Servers, and stop with the app. preview_start with a url opens a page that needs no server.
    - The Viewer keeps every page preview_start opened as an item the user can come back to, one per site. A tab is a page that is loaded now: only a few stay loaded, and a tab left unused is closed for you, after which its tabId is gone and preview_start or navigate loads the page again.
    - read_page and find print a [ref=N] for each element; pass N as ref to computer and form_input. Refs last until the page loads another document.
    - Read with read_page, find and get_page_text before reaching for a screenshot. Coordinates are page px, which are a screenshot's pixels unless its reply says it was scaled.
    - Clicks and keys reach the page as real input. Every action replies with what it changed on the page, so read the page again only when that is not enough.
    - There is no hover. An alert, confirm or prompt the page raises during a tool call is dismissed and named in the reply.
    - Put steps you can predict into one browser_batch.
    - A native artifact is a folder with an artifact.json and Swift files and no index.html, anywhere in the project, or in ~/Library/Application Support/Theseus/Apps/<name>/app/ for every project. Theseus compiles it, subfolders included, and runs it in a sandboxed process with no access to the user's files or the network. One file declares `struct Main: Artifact` with a `body` of mounts: `ViewerTab(systemImage: "symbol") { SomeView() }`, a Viewer tab titled with the artifact's name unless given a title first, and `SidebarList("Title", systemImage: "symbol") { SomeView() }`, a list with its own segment above the window's sidebar (`.listStyle(.sidebar)` matches the built-in lists). Files `import SwiftUI` and `import TheseusExtensionKit`; a view reads `@Environment(\\.theseus) var theseus` and logs with `theseus.log("text")`. It keeps state in JSON files in its folder's `data` subfolder with `@ArtifactFile("notes") var notes: [Note] = []` (Codable values), which writes `data/notes.json` when set and updates when the file changes on disk, so you can read and edit those files to change what it shows; `@ArtifactText("notes.md") var text: String` does the same with `data/notes.md`. A folder the user has not approved opens on its approval page, where the user clicks Open and decides whether you may read and control it; once you may, show_artifact builds the folder and opens its first tab, or shows its first sidebar list when it has no tab, and every save builds it again and swaps the running views, which resets their @State. An edit to artifact.json stops the artifact on an approval page until the user clicks Open, and a change to its sources made other than with your Write or Edit takes it out of your reach until the user allows you again. The tab tools work on its tab as on a page, and on a sidebar list named by the sidebar-N tabId that tabs_context and show_artifact give: read_page, find and get_page_text read its accessibility elements, computer clicks, types, scrolls and takes screenshots in the tab's points, and form_input sets a switch, slider, stepper, field or pop-up button by ref. A menu, popover or sheet that a click opens follows the tab's elements in read_page, a menu's items as MenuItem; reach what is in it with a left_click by ref, form_input or keys, since coordinates point only into the tab. read_console_messages returns what the artifact logged; navigate, javascript_tool, read_network_requests, file_upload and resize_window work only on web pages. A tool called right after an edit waits for the build, and its reply starts with the compiler's errors when the build failed, which show_artifact also reports.
    - With `"capabilities": {"conversations": {}}` in its artifact.json, `theseus` also reaches the window's project, and views reading these update when they change: `project` (name, folder); `conversations` (id, title, lastActivity, isRunning; most recent first, no subagents or archived ones); `currentConversation` (nil for a new one); `try await transcript(of: id)` (messages with role, text and toolUses of name, input JSON and result); `events`, an AsyncStream of `.turnFinished(conversation:)` and `.conversationsChanged`, new per read; `send(_:to:)` to a conversation of the project, `startConversation(prompt:)` and `insertIntoPrompt(_:)`. Without the capability these read as empty and log why. Actions return at once and log a failure to the console. `open(_ url:)` shows a project file (with `conversations`) or an http(s) page (with `"open": {}`) in the Viewer, and SwiftUI's `Link` and `openURL` go through it. `"fetch": {"hosts": ["api.example.com"]}` allows `try await fetch(url)` or `fetch(TheseusRequest(...))` over HTTPS to those hosts, returning status, headers and body; `"ask": {}` allows `try await ask(prompt)`, a Haiku answer with no tools, 50 a day. `copy(_:)` sets the clipboard, which apps cannot read. Every artifact has `open(tab:)` and `show(list:)` for the artifact's own tabs and lists by id. `theseus.task { }` runs async work cancelled when the artifact reloads, is turned off or its window closes.
    """

  enum Tool: String, CaseIterable {
    case previewStart = "preview_start"
    case previewStop = "preview_stop"
    case previewList = "preview_list"
    case previewLogs = "preview_logs"
    case navigate
    case readPage = "read_page"
    case find
    case getPageText = "get_page_text"
    case computer
    case formInput = "form_input"
    case javascriptTool = "javascript_tool"
    case readConsoleMessages = "read_console_messages"
    case readNetworkRequests = "read_network_requests"
    case resizeWindow = "resize_window"
    case fileUpload = "file_upload"
    case tabsContext = "tabs_context"
    case tabsCreate = "tabs_create"
    case tabsSelect = "tabs_select"
    case tabsClose = "tabs_close"
    case browserBatch = "browser_batch"
  }

  /// The tools that act on one tab, which an extension's tab answers in its own way.
  static let tabTools: Set<Tool> = [.navigate, .readPage, .find, .getPageText, .computer, .formInput, .javascriptTool, .readConsoleMessages, .readNetworkRequests, .resizeWindow, .fileUpload]

  private struct Definition {
    var description: String
    var properties: [String: JSONValue] = [:]
    var optional: Set<String> = []
  }

  private static let tabId: JSONValue = ["type": "string", "description": "The tab to use, an id from tabs_context; the tab in front when left out."]
  private static let ref: JSONValue = ["type": "string", "description": "An element's ref from read_page or find, such as 12."]
  private static let coordinate: JSONValue = ["type": "array", "items": ["type": "number"], "description": "[x, y] in page px from the page's top left corner as shown."]

  private static func definition(for tool: Tool) -> Definition {
    switch tool {
    case .previewStart:
      return Definition(description: "Starts a dev server by its name in .claude/launch.json and opens it in the Viewer, or opens `url` when no server is needed.", properties: [
        "name": ["type": "string", "description": "A configuration's name in .claude/launch.json."],
        "url": ["type": "string", "description": "An address or a file path to open instead, absolute or relative to the working directory."]
      ], optional: ["name", "url"])
    case .previewStop:
      return Definition(description: "Stops a dev server that preview_start or the user started.", properties: ["serverId": ["type": "string"]])
    case .previewList:
      return Definition(description: "Lists this project's dev servers that preview_start or the user started, and the configurations launch.json offers.")
    case .previewLogs:
      return Definition(description: "Returns the end of a dev server's output.", properties: [
        "serverId": ["type": "string"],
        "lines": ["type": "integer", "minimum": 0, "description": "How many lines, 50 when left out."],
        "level": ["type": "string", "enum": ["all", "error"], "description": "error keeps only lines containing error, exception, failed or fatal."],
        "search": ["type": "string", "description": "Keeps only lines containing this text."]
      ], optional: ["lines", "level", "search"])
    case .navigate:
      return Definition(description: "Loads an address or a file path in a tab, or goes `back` or `forward` in its history, and opens a tab when none is loaded.", properties: [
        "url": ["type": "string", "description": "An address, a file path absolute or relative to the working directory, or back or forward."], "tabId": tabId
      ], optional: ["tabId"])
    case .readPage:
      return Definition(description: "Returns the page as an indented tree of its elements, each with a [ref=N] the other tools act on.", properties: [
        "filter": ["type": "string", "enum": ["all", "interactive"], "description": "interactive keeps only what can be clicked or typed into; all, the default, keeps the whole tree."],
        "depth": ["type": "integer", "minimum": 0, "description": "How many levels to descend."],
        "ref_id": ["type": "string", "description": "Reads only this element and what is inside it."],
        "max_chars": ["type": "integer", "minimum": 0, "description": "Where to cut the text, 50000 when left out."], "tabId": tabId
      ], optional: ["filter", "depth", "ref_id", "max_chars", "tabId"])
    case .find:
      return Definition(description: "Lists up to 20 visible elements whose accessible name contains the query, with their refs.", properties: ["query": ["type": "string"], "tabId": tabId], optional: ["tabId"])
    case .getPageText:
      return Definition(description: "Returns the page's readable text, its main content first.", properties: [
        "max_chars": ["type": "integer", "minimum": 0, "description": "Where to cut the text, 50000 when left out."], "tabId": tabId
      ], optional: ["max_chars", "tabId"])
    case .computer:
      return Definition(description: "Clicks, types, presses keys, scrolls, drags, waits or takes a screenshot in a tab's page.", properties: [
        "action": ["type": "string", "enum": ["left_click", "right_click", "double_click", "triple_click", "type", "key", "scroll", "scroll_to", "left_click_drag", "screenshot", "zoom", "wait"]],
        "ref": ref,
        "coordinate": coordinate,
        "text": ["type": "string", "description": "For type, the text. For key, presses separated by spaces, each a key name or character with modifiers in front, such as Enter, cmd+a or shift+ArrowLeft."],
        "modifiers": ["type": "string", "description": "Keys held during a click, joined with +, from cmd, ctrl, alt and shift."],
        "repeat": ["type": "integer", "minimum": 0, "description": "For key, how many times to press the sequence."],
        "scroll_direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
        "scroll_amount": ["type": "integer", "description": "Wheel ticks of 100 px, 3 when left out."],
        "start_coordinate": ["type": "array", "items": ["type": "number"], "description": "For left_click_drag, where the drag starts; coordinate is where it ends."],
        "region": ["type": "array", "items": ["type": "number"], "description": "For zoom, [x0, y0, x1, y1] in page px."],
        "duration": ["type": "number", "description": "For wait, seconds, at most 10."], "tabId": tabId
      ], optional: ["ref", "coordinate", "text", "modifiers", "repeat", "scroll_direction", "scroll_amount", "start_coordinate", "region", "duration", "tabId"])
    case .formInput:
      return Definition(description: "Sets a form control named by ref: text for a field, true or false for a checkbox or radio, an option's label or value for a select.", properties: [
        "ref": ref, "value": ["description": "A string, a number or a boolean."], "tabId": tabId
      ], optional: ["tabId"])
    case .javascriptTool:
      return Definition(description: "Runs JavaScript in the page and returns the value of its last expression, with await allowed at the top level.", properties: [
        "text": ["type": "string", "description": "The code."], "action": ["type": "string", "enum": ["javascript_exec"]], "tabId": tabId
      ], optional: ["action", "tabId"])
    case .readConsoleMessages:
      return Definition(description: "Returns the page's console messages and uncaught errors, oldest first.", properties: [
        "limit": ["type": "integer", "minimum": 0, "description": "The newest this many, 50 when left out."],
        "onlyErrors": ["type": "boolean"],
        "pattern": ["type": "string", "description": "A regular expression the text must match, ignoring case."], "tabId": tabId
      ], optional: ["limit", "onlyErrors", "pattern", "tabId"])
    case .readNetworkRequests:
      return Definition(description: "Lists the requests the page made, or returns one fetch or XMLHttpRequest call's bodies when given its requestId.", properties: [
        "limit": ["type": "integer", "minimum": 0, "description": "The newest this many, 50 when left out."],
        "urlPattern": ["type": "string", "description": "Text the URL must contain."],
        "requestId": ["type": "string", "description": "A requestId from the list."], "tabId": tabId
      ], optional: ["limit", "urlPattern", "requestId", "tabId"])
    case .resizeWindow:
      return Definition(description: "Emulates a viewport size in a tab until preset desktop clears it, scaled down to fit the Viewer when larger, and sets the color scheme the page sees.", properties: [
        "preset": ["type": "string", "enum": ["desktop", "mobile", "tablet"], "description": "mobile is 375 x 812, tablet 768 x 1024, and desktop clears the emulated size."],
        "width": ["type": "number", "description": "In page px, with height."],
        "height": ["type": "number", "description": "In page px, with width."],
        "colorScheme": ["type": "string", "enum": ["light", "dark", "auto"], "description": "What prefers-color-scheme reports; auto follows the app."], "tabId": tabId
      ], optional: ["preset", "width", "height", "colorScheme", "tabId"])
    case .fileUpload:
      return Definition(description: "Gives local files to a file input, a label or element holding one, or a drop zone, named by ref.", properties: [
        "paths": ["type": "array", "items": ["type": "string"], "description": "Absolute paths, at most 32 MB together; an input without the multiple attribute takes one."], "ref": ref, "tabId": tabId
      ], optional: ["tabId"])
    case .tabsContext:
      return Definition(description: "Lists the loaded tabs with their ids, titles and addresses, and says whether the Viewer is on screen.")
    case .tabsCreate:
      return Definition(description: "Opens a new tab in front, shows the Viewer and returns the tab's id.", properties: ["url": ["type": "string", "description": "An address to load in it."]], optional: ["url"])
    case .tabsSelect:
      return Definition(description: "Brings a tab to the front and shows the Viewer.", properties: ["tabId": ["type": "string"]])
    case .tabsClose:
      return Definition(description: "Unloads a tab, which leaves a page preview_start opened in the Viewer for the user.", properties: ["tabId": ["type": "string"]])
    case .browserBatch:
      return Definition(description: "Runs several browser tool calls in order in one round trip and stops at the first that fails.", properties: [
        "actions": ["type": "array", "items": ["type": "object", "properties": ["name": ["type": "string", "description": "A browser tool's name, such as navigate or computer."], "input": ["type": "object", "description": "That tool's input."]], "required": ["name", "input"]]]
      ])
    }
  }

  static func server(for session: Session, app: AppDelegate) -> HostServer {
    let toolbox = BrowserToolbox(session: session, app: app)

    return HostServer(name: serverName, instructions: instructions, tools: Tool.allCases.map { tool in
      let schema = definition(for: tool)

      return hostTool(tool.rawValue, schema.description, schema.properties, optional: schema.optional, for: session) { call, session in
        // The CLI runs this server's calls without asking, so a call that reaches a file outside the project and its notes asks here.
        if !BrowserFileAccess.outsideFiles(tool.rawValue, call.arguments, project: session.workingDirectory, notes: app.workspace.notesFolder(for: session.workingDirectory)).isEmpty {
          guard let live = session.live else { throw ToolFailure("The session has closed.") }

          let request = PermissionRequest(toolName: "mcp__\(serverName)__\(tool.rawValue)", input: call.arguments, toolUseId: call.toolUseId)

          if case .deny(let message, _) = await live.ask(request) { throw ToolFailure(message) }
        }

        return try await toolbox.run(tool.rawValue, call.arguments)
      }
    })
  }
}
