import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import UniformTypeIdentifiers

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
    """

  private struct Definition {
    var name: String
    var description: String
    var properties: [String: JSONValue] = [:]
    var optional: Set<String> = []
  }

  private static let tabId: JSONValue = ["type": "string", "description": "The tab to use, an id from tabs_context; the tab in front when left out."]
  private static let ref: JSONValue = ["type": "string", "description": "An element's ref from read_page or find, such as 12."]
  private static let coordinate: JSONValue = ["type": "array", "items": ["type": "number"], "description": "[x, y] in page px from the page's top left corner as shown."]

  private static let definitions = [
    Definition(name: "preview_start", description: "Starts a dev server by its name in .claude/launch.json and opens it in the Viewer, or opens `url` when no server is needed.", properties: [
      "name": ["type": "string", "description": "A configuration's name in .claude/launch.json."],
      "url": ["type": "string", "description": "An address or a file path to open instead, absolute or relative to the working directory."]
    ], optional: ["name", "url"]),
    Definition(name: "preview_stop", description: "Stops a dev server that preview_start or the user started.", properties: ["serverId": ["type": "string"]]),
    Definition(name: "preview_list", description: "Lists this project's dev servers that preview_start or the user started, and the configurations launch.json offers."),
    Definition(name: "preview_logs", description: "Returns the end of a dev server's output.", properties: [
      "serverId": ["type": "string"],
      "lines": ["type": "integer", "description": "How many lines, 50 when left out."],
      "level": ["type": "string", "enum": ["all", "error"], "description": "error keeps only lines containing error, exception, failed or fatal."],
      "search": ["type": "string", "description": "Keeps only lines containing this text."]
    ], optional: ["lines", "level", "search"]),
    Definition(name: "navigate", description: "Loads an address or a file path in a tab, or goes `back` or `forward` in its history, and opens a tab when none is loaded.", properties: [
      "url": ["type": "string", "description": "An address, a file path absolute or relative to the working directory, or back or forward."], "tabId": tabId
    ], optional: ["tabId"]),
    Definition(name: "read_page", description: "Returns the page as an indented tree of its elements, each with a [ref=N] the other tools act on.", properties: [
      "filter": ["type": "string", "enum": ["all", "interactive"], "description": "interactive keeps only what can be clicked or typed into; all, the default, keeps the whole tree."],
      "depth": ["type": "integer", "description": "How many levels to descend."],
      "ref_id": ["type": "string", "description": "Reads only this element and what is inside it."],
      "max_chars": ["type": "integer", "description": "Where to cut the text, 50000 when left out."], "tabId": tabId
    ], optional: ["filter", "depth", "ref_id", "max_chars", "tabId"]),
    Definition(name: "find", description: "Lists up to 20 visible elements whose accessible name contains the query, with their refs.", properties: ["query": ["type": "string"], "tabId": tabId], optional: ["tabId"]),
    Definition(name: "get_page_text", description: "Returns the page's readable text, its main content first.", properties: [
      "max_chars": ["type": "integer", "description": "Where to cut the text, 50000 when left out."], "tabId": tabId
    ], optional: ["max_chars", "tabId"]),
    Definition(name: "computer", description: "Clicks, types, presses keys, scrolls, drags, waits or takes a screenshot in a tab's page.", properties: [
      "action": ["type": "string", "enum": ["left_click", "right_click", "double_click", "triple_click", "type", "key", "scroll", "scroll_to", "left_click_drag", "screenshot", "zoom", "wait"]],
      "ref": ref,
      "coordinate": coordinate,
      "text": ["type": "string", "description": "For type, the text. For key, presses separated by spaces, each a key name or character with modifiers in front, such as Enter, cmd+a or shift+ArrowLeft."],
      "modifiers": ["type": "string", "description": "Keys held during a click, joined with +, from cmd, ctrl, alt and shift."],
      "repeat": ["type": "integer", "description": "For key, how many times to press the sequence."],
      "scroll_direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
      "scroll_amount": ["type": "integer", "description": "Wheel ticks of 100 px, 3 when left out."],
      "start_coordinate": ["type": "array", "items": ["type": "number"], "description": "For left_click_drag, where the drag starts; coordinate is where it ends."],
      "region": ["type": "array", "items": ["type": "number"], "description": "For zoom, [x0, y0, x1, y1] in page px."],
      "duration": ["type": "number", "description": "For wait, seconds, at most 10."], "tabId": tabId
    ], optional: ["ref", "coordinate", "text", "modifiers", "repeat", "scroll_direction", "scroll_amount", "start_coordinate", "region", "duration", "tabId"]),
    Definition(name: "form_input", description: "Sets a form control named by ref: text for a field, true or false for a checkbox or radio, an option's label or value for a select.", properties: [
      "ref": ref, "value": ["description": "A string, a number or a boolean."], "tabId": tabId
    ], optional: ["tabId"]),
    Definition(name: "javascript_tool", description: "Runs JavaScript in the page and returns the value of its last expression, with await allowed at the top level.", properties: [
      "text": ["type": "string", "description": "The code."], "action": ["type": "string", "enum": ["javascript_exec"]], "tabId": tabId
    ], optional: ["action", "tabId"]),
    Definition(name: "read_console_messages", description: "Returns the page's console messages and uncaught errors, oldest first.", properties: [
      "limit": ["type": "integer", "description": "The newest this many, 50 when left out."],
      "onlyErrors": ["type": "boolean"],
      "pattern": ["type": "string", "description": "A regular expression the text must match, ignoring case."], "tabId": tabId
    ], optional: ["limit", "onlyErrors", "pattern", "tabId"]),
    Definition(name: "read_network_requests", description: "Lists the requests the page made, or returns one fetch or XMLHttpRequest call's bodies when given its requestId.", properties: [
      "limit": ["type": "integer", "description": "The newest this many, 50 when left out."],
      "urlPattern": ["type": "string", "description": "Text the URL must contain."],
      "requestId": ["type": "string", "description": "A requestId from the list."], "tabId": tabId
    ], optional: ["limit", "urlPattern", "requestId", "tabId"]),
    Definition(name: "resize_window", description: "Emulates a viewport size in a tab until preset desktop clears it, scaled down to fit the Viewer when larger, and sets the color scheme the page sees.", properties: [
      "preset": ["type": "string", "enum": ["desktop", "mobile", "tablet"], "description": "mobile is 375 x 812, tablet 768 x 1024, and desktop clears the emulated size."],
      "width": ["type": "number", "description": "In page px, with height."],
      "height": ["type": "number", "description": "In page px, with width."],
      "colorScheme": ["type": "string", "enum": ["light", "dark", "auto"], "description": "What prefers-color-scheme reports; auto follows the app."], "tabId": tabId
    ], optional: ["preset", "width", "height", "colorScheme", "tabId"]),
    Definition(name: "file_upload", description: "Gives local files to a file input, a label or element holding one, or a drop zone, named by ref.", properties: [
      "paths": ["type": "array", "items": ["type": "string"], "description": "Absolute paths, at most 32 MB together; an input without the multiple attribute takes one."], "ref": ref, "tabId": tabId
    ], optional: ["tabId"]),
    Definition(name: "tabs_context", description: "Lists the loaded tabs with their ids, titles and addresses, and says whether the Viewer is on screen."),
    Definition(name: "tabs_create", description: "Opens a new tab in front, shows the Viewer and returns the tab's id.", properties: ["url": ["type": "string", "description": "An address to load in it."]], optional: ["url"]),
    Definition(name: "tabs_select", description: "Brings a tab to the front and shows the Viewer.", properties: ["tabId": ["type": "string"]]),
    Definition(name: "tabs_close", description: "Unloads a tab, which leaves a page preview_start opened in the Viewer for the user.", properties: ["tabId": ["type": "string"]]),
    Definition(name: "browser_batch", description: "Runs several browser tool calls in order in one round trip and stops at the first that fails.", properties: [
      "actions": ["type": "array", "items": ["type": "object", "properties": ["name": ["type": "string", "description": "A browser tool's name, such as navigate or computer."], "input": ["type": "object", "description": "That tool's input."]], "required": ["name", "input"]]]
    ])
  ]

  static func server(for session: Session, app: AppDelegate) -> HostServer {
    let toolbox = BrowserToolbox(session: session, app: app)

    return HostServer(name: serverName, instructions: instructions, tools: definitions.map { definition in
      hostTool(definition.name, definition.description, definition.properties, optional: definition.optional, for: session) { call, _ in try await toolbox.run(definition.name, call.arguments) }
    })
  }
}

/// Runs the browser tools for one session, against the Viewer of the conversation that session is open in.
@MainActor
final class BrowserToolbox {
  private weak var session: Session?
  private weak var app: AppDelegate?

  init(session: Session, app: AppDelegate) {
    self.session = session
    self.app = app
  }

  func run(_ name: String, _ input: JSONValue) async throws -> HostToolResult {
    guard let session, let app, let conversation = app.conversation(for: session) else { throw ToolFailure("This conversation's window is closed, and its Viewer with it.") }

    let viewer = conversation.viewer
    let tabId = input["tabId"]?.string ?? input["tabId"]?.int.map(String.init)

    switch name {
    case "preview_start", "preview_stop", "preview_list", "preview_logs":
      return try await preview(name, input, in: conversation, servers: app.previewServers)
    case "browser_batch":
      return try await batch(input["actions"]?.array ?? [])
    case "tabs_context":
      let lines = viewer.pages.map { "\($0.id)\($0 === viewer.shownPage ? " (in front)" : "")  \($0.title)  \($0.url?.absoluteString ?? "")" }
      return HostToolResult("The Viewer is \(viewer.isOnScreen ? "on screen" : "hidden").\n" + (lines.isEmpty ? "No tabs." : "tabId  title  address\n" + lines.joined(separator: "\n")))
    case "tabs_create":
      let tab = viewer.openPage(isUsers: false)

      viewer.drive(tab)
      viewer.show()
      guard let address = input["url"]?.string else { return "Opened tab \(tab.id)." }

      return HostToolResult("Opened tab \(tab.id). " + (try await load(address, in: tab, viewer: viewer)))
    case "tabs_select":
      viewer.bring(try viewer.page(tabId))
      viewer.show()
      return "Tab \(tabId ?? "") is in front."
    case "tabs_close":
      viewer.close(try viewer.page(tabId))
      return "Closed tab \(tabId ?? "")."
    case "navigate":
      // The Viewer comes on screen with its first tab; after that the user decides whether it shows.
      let isFirst = viewer.pages.isEmpty
      let tab = isFirst ? viewer.openPage(isUsers: false) : try viewer.page(tabId)

      if isFirst { viewer.show() }

      return HostToolResult(try await load(try input.text("url"), in: tab, viewer: viewer))
    default:
      return try await page(name, input, in: try viewer.page(tabId), viewer: viewer)
    }
  }

  /// Loads an address, or moves through the tab's history, and waits for the page.
  private func load(_ address: String, in tab: LivePage, viewer: Viewer) async throws -> String {
    viewer.drive(tab)
    tab.driving += 1
    defer { tab.driving -= 1 }

    switch address {
    case "back":
      guard tab.webView.canGoBack else { throw ToolFailure("The tab has no page to go back to.") }
      tab.webView.goBack()
    case "forward":
      guard tab.webView.canGoForward else { throw ToolFailure("The tab has no page to go forward to.") }
      tab.webView.goForward()
    default:
      try viewer.load(address, in: tab)
    }

    try await tab.loaded()
    return (["Loaded \(tab.url?.absoluteString ?? address) (\(tab.title))."] + tab.takeDialogNotes()).joined(separator: "\n")
  }

  private func page(_ name: String, _ input: JSONValue, in tab: LivePage, viewer: Viewer) async throws -> HostToolResult {
    viewer.drive(tab)

    switch name {
    case "read_page":
      let limit = input["max_chars"]?.int ?? 50000
      let result = try await tab.ask(["op": "readPage", "filter": input["filter"]?.string ?? "all", "maxChars": limit, "ref": try input["ref_id"].map { try LivePage.ref($0) } ?? NSNull(), "depth": input["depth"]?.int ?? NSNull(), "prefix": "", "viewport": false, "clip": NSNull()])

      return HostToolResult("\(tab.title)  \(tab.url?.absoluteString ?? "")\n\(result["text"]?.string ?? "")\(result["truncated"]?.bool == true ? "\n(cut at \(limit) characters; read a part with ref_id or raise max_chars)" : "")")
    case "find":
      let query = try input.text("query")
      let matches = try await tab.ask(["op": "find", "name": query, "role": ""])["matches"]?.array ?? []
      guard !matches.isEmpty else { return "Nothing visible is named \"\(query)\"." }

      return HostToolResult(matches.map { match in
        "[ref=\(match["ref"]?.int ?? 0)] \(match["role"]?.string ?? "") \"\(match["name"]?.string ?? "")\" <\(match["tag"]?.string ?? "")>\(match["inViewport"]?.bool == false ? " (offscreen)" : "")\(match["disabled"]?.bool == true ? " (disabled)" : "")"
      }.joined(separator: "\n"))
    case "get_page_text":
      let limit = input["max_chars"]?.int ?? 50000
      let result = try await tab.ask(["op": "pageText", "maxChars": limit, "format": "text", "ref": NSNull()])

      return HostToolResult("\(tab.title)  \(tab.url?.absoluteString ?? "")\n\(result["text"]?.string ?? "")\(result["truncated"]?.bool == true ? "\n(cut at \(limit) characters)" : "")")
    case "form_input":
      let ref = try LivePage.ref(input["ref"])
      guard let value = input["value"] else { throw ToolFailure("form_input needs a value.") }

      return HostToolResult(try await tab.acting { try await tab.setControl(ref, to: value) })
    case "javascript_tool":
      tab.driving += 1
      defer { tab.driving -= 1 }

      return HostToolResult(([try await tab.run(try input.text("text"))] + tab.takeDialogNotes()).joined(separator: "\n"))
    case "read_console_messages":
      return HostToolResult(try await tab.consoleText(limit: input["limit"]?.int ?? 50, onlyErrors: input["onlyErrors"]?.bool ?? false, pattern: input["pattern"]?.string))
    case "read_network_requests":
      let requestId = input["requestId"].map { $0.int ?? Int($0.string ?? "") ?? -1 }

      return HostToolResult(try await tab.requestsText(limit: input["limit"]?.int ?? 50, pattern: input["urlPattern"]?.string, id: requestId))
    case "computer":
      return try await computer(input, in: tab)
    case "resize_window":
      return HostToolResult(try resize(tab, input))
    case "file_upload":
      let ref = try LivePage.ref(input["ref"])
      let files = try uploadFiles(input["paths"]?.array?.compactMap(\.string) ?? [])

      return HostToolResult(try await tab.acting {
        let result = try await tab.ask(["op": "upload", "ref": ref, "files": files])
        let names = files.compactMap { $0["name"] as? String }.joined(separator: ", ")
        return result["via"]?.string == "drop" ? "Dropped \(names) on \(result["target"]?.string ?? "ref \(ref)")." : "Set \(result["target"]?.string ?? "ref \(ref)") to \(names)."
      })
    default:
      throw ToolFailure("The browser has no tool named \(name).")
    }
  }

  private func computer(_ input: JSONValue, in tab: LivePage) async throws -> HostToolResult {
    let action = try input.text("action")

    switch action {
    case "left_click", "double_click", "triple_click", "right_click":
      let clicks = ["double_click": 2, "triple_click": 3][action] ?? 1

      return HostToolResult(try await tab.acting { try await tab.click(input, clicks: clicks, isRight: action == "right_click") })
    case "type":
      let text = try input.text("text")

      return HostToolResult(try await tab.acting {
        try await tab.press(text.map(BrowserKeys.stroke(typing:)))
        return "Typed \(text.count) characters."
      })
    case "key":
      let strokes = try input.text("text").split(separator: " ").map { try BrowserKeys.stroke(named: String($0)) }
      let times = max(1, min(input["repeat"]?.int ?? 1, 100))

      return HostToolResult(try await tab.acting {
        try await tab.press(Array(repeating: strokes, count: times).flatMap(\.self))
        return "Pressed \(input["text"]?.string ?? "")\(times > 1 ? " \(times) times" : "")."
      })
    case "left_click_drag":
      let start = try LivePage.point(input["start_coordinate"], "start_coordinate")
      let end = try LivePage.point(input["coordinate"])

      return HostToolResult(try await tab.acting {
        try await tab.drag(from: start, to: end)
        return "Dragged from (\(Int(start.x)), \(Int(start.y))) to (\(Int(end.x)), \(Int(end.y)))."
      })
    case "scroll":
      return HostToolResult(try await tab.scroll(input))
    case "scroll_to":
      let ref = try LivePage.ref(input["ref"])

      try await tab.ask(["op": "scrollIntoView", "ref": ref])
      return "Scrolled ref \(ref) into view."
    case "wait":
      try await Task.sleep(for: .seconds(max(0, min(input["duration"]?.number ?? 1, 10))))
      return "Waited."
    case "screenshot":
      let shot = try await tab.picture()
      let scaled = shot.scale < 1 ? "; shown at \(Int(shot.scale * 100))%, so multiply its pixels by \(String(format: "%.2f", 1 / shot.scale)) for page px" : ""

      return HostToolResult("Tab \(tab.id) as shown, \(Int(shot.size.width)) x \(Int(shot.size.height)) page px\(scaled).", images: [shot.image])
    case "zoom":
      guard let region = input["region"]?.array?.compactMap(\.number), region.count == 4, region[2] > region[0], region[3] > region[1] else { throw ToolFailure("region must be [x0, y0, x1, y1] in page px.") }

      let shot = try await tab.picture(of: CGRect(x: region[0], y: region[1], width: region[2] - region[0], height: region[3] - region[1]), scale: 2)

      return HostToolResult("That region at \(Int(shot.scale * 100))%.", images: [shot.image])
    default:
      throw ToolFailure(action == "hover" ? "The browser cannot hover; click the element, or read what it would show with read_page." : "computer has no action named \(action).")
    }
  }

  private func resize(_ tab: LivePage, _ input: JSONValue) throws -> String {
    var lines: [String] = []

    if let scheme = input["colorScheme"]?.string {
      let names = ["light": NSAppearance.Name.aqua, "dark": .darkAqua]
      guard scheme == "auto" || names[scheme] != nil else { throw ToolFailure("colorScheme is light, dark or auto.") }

      tab.webView.appearance = names[scheme].flatMap(NSAppearance.init(named:))
      lines.append("The page sees the \(scheme == "auto" ? "app's" : scheme) color scheme.")
    }

    let presets = ["mobile": NSSize(width: 375, height: 812), "tablet": NSSize(width: 768, height: 1024)]
    let preset = input["preset"]?.string

    if preset == "desktop" {
      tab.viewport = nil
      lines.append("Viewport emulation cleared; the tab fills the Viewer again.")
    } else if let size = preset.flatMap({ presets[$0] }) ?? input["width"]?.number.flatMap({ width in input["height"]?.number.map { NSSize(width: width, height: $0) } }) {
      guard size.width >= 100, size.height >= 100, size.width <= 4000, size.height <= 4000 else { throw ToolFailure("width and height are 100 to 4000 page px.") }

      tab.viewport = size
      tab.webView.superview?.layoutSubtreeIfNeeded()
      let shown = tab.webView.pageZoom < 1 ? ", shown at \(Int((tab.webView.pageZoom * 100).rounded()))% to fit" : ""
      lines.append("Viewport set to \(Int(size.width)) x \(Int(size.height)) page px\(shown). Clear it with preset desktop when done.")
    } else if preset != nil || input["width"] != nil || input["height"] != nil {
      throw ToolFailure("Give preset desktop, mobile or tablet, or both width and height.")
    }

    guard !lines.isEmpty else { throw ToolFailure("Give a preset, a width and height, or a colorScheme.") }

    return lines.joined(separator: "\n")
  }

  /// Each file's name, type, date and bytes as the page script's `upload` takes them. Sizes are checked before anything is read.
  private func uploadFiles(_ paths: [String]) throws -> [[String: Any]] {
    guard !paths.isEmpty else { throw ToolFailure("file_upload needs paths.") }

    var total = 0
    var files: [(url: URL, modified: Date)] = []

    for path in paths {
      guard path.hasPrefix("/") else { throw ToolFailure("\(path) is not an absolute path; nothing was uploaded.") }

      let url = URL(filePath: path)
      let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
      guard let values, values.isRegularFile == true else { throw ToolFailure("\(path) is not a file that can be read; nothing was uploaded.") }

      total += values.fileSize ?? 0
      guard total <= 32 * 1_048_576 else { throw ToolFailure("The files come to more than 32 MB; nothing was uploaded.") }

      files.append((url, values.contentModificationDate ?? .now))
    }

    return try files.map { url, modified in
      [
        "name": url.lastPathComponent, "mimeType": UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "",
        "lastModified": (modified.timeIntervalSince1970 * 1000).rounded(), "data": try Data(contentsOf: url).base64EncodedString()
      ]
    }
  }

  private func preview(_ name: String, _ input: JSONValue, in conversation: ConversationController, servers: PreviewServers) async throws -> HostToolResult {
    let project = conversation.folder

    switch name {
    case "preview_start":
      var started = ""
      let address: String

      if let configuration = input["name"]?.string {
        let server = try await servers.start(configuration, in: project) { name, command, directory, environment in
          try await self.approvePreview(name, command: command, directory: directory, environment: environment, in: conversation)
        }

        started = "\(configuration) is running as \(server.id). "
        address = server.url.absoluteString
      } else {
        address = try input.text("url")
      }

      // A page of the same site is loaded where that site shows; anything else gets a tab of its own unless the one in front is blank.
      guard conversation.window != nil else { throw ToolFailure("This conversation's window is closed.") }
      guard let target = BrowserAddress.url(from: address, in: project) else { throw ToolFailure("\(address) is not an address.") }

      let viewer = conversation.viewer
      let tab = viewer.page(showing: target, isUsers: false)

      viewer.bring(tab)
      viewer.show()

      let loaded = try await load(address, in: tab, viewer: viewer)
      // Sharp at the width the transcript's card draws it.
      let thumbnail = try await tab.picture(scale: min(2, 840 / max(tab.webView.bounds.width, 1)))

      return HostToolResult("\(started)\(loaded)\nThe user sees it in the Viewer.", images: [thumbnail.image], meta: [pageAddressKey: .string(tab.url?.absoluteString ?? address)])
    case "preview_stop":
      let server = try servers.server(try input.text("serverId"), in: project)

      servers.stop(server)
      return "Stopped \(server.name)."
    case "preview_list":
      let lines = servers.servers.filter { $0.project == project.standardizedFileURL }.map { "\($0.id)  \($0.name)  \($0.url.absoluteString)  \($0.ending ?? "running")" }
      let offered = (try? PreviewServers.configurations(in: project).map(\.name)) ?? []

      return HostToolResult((lines.isEmpty ? ["No servers started."] : ["serverId  name  address  state"] + lines).joined(separator: "\n") + "\nlaunch.json offers: \(offered.isEmpty ? "nothing" : offered.joined(separator: ", "))")
    default:
      let server = try servers.server(try input.text("serverId"), in: project)
      let count = input["lines"] ?? 50
      guard let lines = count.int, lines >= 0 else { throw ToolFailure("lines must be a nonnegative integer.") }

      return HostToolResult(await servers.logText(server, lines: lines, onlyErrors: input["level"]?.string == "error", search: input["search"]?.string))
    }
  }

  private func approvePreview(_ name: String, command: [String], directory: URL, environment: [String: String], in conversation: ConversationController) async throws {
    guard let window = conversation.window else { throw ToolFailure("This conversation's window is closed.") }

    let alert = NSAlert()
    alert.messageText = String(localized: .serverApproveStart(server: name))
    alert.informativeText = command.map { String(reflecting: $0) }.joined(separator: " ") + "\n\n" + directory.path

    if !environment.isEmpty {
      alert.informativeText += "\n\n" + String(localized: .serverEnvironmentOverrides(keys: environment.keys.sorted().joined(separator: ", ")))
    }

    alert.addButton(withTitle: String(localized: .serverStart))
    let cancel = alert.addButton(withTitle: String(localized: .commonCancel))
    cancel.keyEquivalent = "\u{1b}"
    window.makeKeyAndOrderFront(nil)
    let answer = try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return await alert.beginSheetModal(for: window)
    } onCancel: {
      Task { @MainActor in
        if alert.window.sheetParent === window { window.endSheet(alert.window, returnCode: .abort) }
      }
    }

    guard answer == .alertFirstButtonReturn else { throw ToolFailure("The user did not approve starting \(name).") }
  }

  /// Runs each action in turn. A failure ends the batch there, and what the earlier actions returned still reaches the model.
  private func batch(_ actions: [JSONValue]) async throws -> HostToolResult {
    guard !actions.isEmpty else { throw ToolFailure("browser_batch needs actions, each {name, input}.") }

    var result = HostToolResult("")
    var lines: [String] = []

    for (index, action) in actions.enumerated() {
      let name = action["name"]?.string ?? ""

      do {
        guard name != "browser_batch" else { throw ToolFailure("A batch cannot hold another batch.") }

        let step = try await run(name, action["input"] ?? [:])

        lines.append("\(index + 1). \(name): \(step.text)")
        result.images += step.images
      } catch {
        lines.append("\(index + 1). \(name) failed: \(error.localizedDescription)")
        if index + 1 < actions.count { lines.append("The actions after it did not run.") }
        break
      }
    }

    result.text = lines.joined(separator: "\n")
    return result
  }
}

private extension JSONValue {
  /// A required string argument.
  func text(_ key: String) throws -> String {
    guard let value = self[key]?.string else { throw ToolFailure("\(key) is required.") }

    return value
  }
}
