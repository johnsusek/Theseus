import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusUI
import UniformTypeIdentifiers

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

    func drivenPage() throws -> LivePage {
      let tab = try viewer.livePages.page(tabId)

      viewer.drive(tab)
      return tab
    }

    guard let tool = BrowserTools.Tool(rawValue: name) else { throw ToolFailure("The browser has no tool named \(name).") }

    // Counts go to prefix and suffix, which trap on a negative one.
    for key in ["max_chars", "limit", "lines", "depth", "repeat"] where (input[key]?.int ?? 0) < 0 {
      throw ToolFailure("\(key) must be 0 or more.")
    }

    let sidebar = conversation.host.split.container?.extensionLists

    // An extension's sidebar list or tab takes the tools that act on a tab itself. A list is reached only by its id.
    if BrowserTools.tabTools.contains(tool), let page = tabId.flatMap({ sidebar?.page(withId: $0) }) { return try await page.run(tool, input) }

    if BrowserTools.tabTools.contains(tool), let page = viewer.extensionTab(tabId) {
      viewer.drive(page)
      return try await page.run(tool, input)
    }

    if BrowserTools.tabTools.contains(tool), tool != .navigate, tabId == nil, viewer.shownMod != nil {
      throw ToolFailure("The tab in front is a mod's pane, which the browser tools can't reach in this version.")
    }

    switch tool {
    case .previewStart:
      return try await startPreview(input, in: conversation, servers: app.previewServers)
    case .previewStop:
      let servers = app.previewServers
      let server = try servers.server(try input.text("serverId"), in: conversation.folder)

      servers.stop(server)
      return "Stopped \(server.name)."
    case .previewList:
      let project = conversation.folder
      let servers = app.previewServers
      let lines = servers.runs.compactMap { run -> String? in
        guard run.project == project.standardizedFileURL, let url = run.url else { return nil }

        return "\(run.id)  \(run.name)  \(url.absoluteString)  \(run.ending ?? "running")"
      }
      let offered: String

      // A missing or malformed launch.json says so in the reply, with how to write one.
      do {
        let names = try PreviewServers.configurations(in: project).map(\.name)
        offered = "launch.json offers: \(names.isEmpty ? "nothing" : names.joined(separator: ", "))"
      } catch {
        offered = error.localizedDescription
      }

      return HostToolResult((lines.isEmpty ? ["No servers started."] : ["serverId  name  address  state"] + lines).joined(separator: "\n") + "\n" + offered)
    case .previewLogs:
      let servers = app.previewServers
      let server = try servers.server(try input.text("serverId"), in: conversation.folder)
      let count = input["lines"] ?? 50
      guard let lines = count.int, lines >= 0 else { throw ToolFailure("lines must be a nonnegative integer.") }

      return HostToolResult(await servers.logText(server, lines: lines, onlyErrors: input["level"]?.string == "error", search: input["search"]?.string))
    case .browserBatch:
      return try await batch(input["actions"]?.array ?? [])
    case .tabsContext:
      let extensions = viewer.extensionPages.loaded.map { "\($0.id)\($0 === viewer.shownExtension ? " (in front)" : "")  \($0.toolLabel) (native artifact tab)" }
      let lists = (sidebar?.loaded ?? []).map { "\($0.id)\($0 === sidebar?.shown ? " (in the sidebar)" : "")  \($0.toolLabel) (native artifact sidebar list)" }
      let lines = viewer.livePages.loaded.map { "\($0.id)\($0 === viewer.shownPage ? " (in front)" : "")  \($0.title)  \($0.url?.absoluteString ?? "")" } + extensions + lists
      return HostToolResult("The Viewer is \(viewer.isVisible ? "on screen" : "hidden").\n" + (lines.isEmpty ? "No tabs." : "tabId  title  address\n" + lines.joined(separator: "\n")))
    case .tabsCreate:
      let tab = viewer.openPage(isUsers: false)

      viewer.drive(tab)
      viewer.show()
      guard let address = input["url"]?.string else { return "Opened tab \(tab.id)." }

      return HostToolResult("Opened tab \(tab.id). " + (try await load(address, in: tab, viewer: viewer)))
    case .tabsSelect:
      if let id = tabId, let address = sidebar?.page(withId: id).flatMap({ MountAddress($0.itemId) }) {
        conversation.host.split.showSidebar(.extensionList(address))
        return "Sidebar list \(id) is showing."
      }

      if let page = tabId.flatMap(viewer.extensionPages.page(withId:)) { viewer.present(page.itemId) } else { viewer.bring(try viewer.livePages.page(tabId)) }

      viewer.show()
      return "Tab \(tabId ?? "") is in front."
    case .tabsClose:
      if let page = tabId.flatMap(viewer.extensionPages.page(withId:)) { viewer.closeTab(page.itemId) } else { viewer.close(try viewer.livePages.page(tabId)) }

      return "Closed tab \(tabId ?? "")."
    case .navigate:
      // The Viewer comes on screen with its first tab; after that the user decides whether it shows.
      let isFirst = viewer.livePages.loaded.isEmpty
      let tab = isFirst ? viewer.openPage(isUsers: false) : try viewer.livePages.page(tabId)

      if isFirst { viewer.show() }

      return HostToolResult(try await load(try input.text("url"), in: tab, viewer: viewer))
    case .readPage:
      let tab = try drivenPage()
      let limit = input["max_chars"]?.int ?? 50000
      let result = try await tab.ask(["op": "readPage", "filter": input["filter"]?.string ?? "all", "maxChars": limit, "ref": try input["ref_id"].map { try LivePage.ref($0) } ?? NSNull(), "depth": input["depth"]?.int ?? NSNull(), "prefix": "", "viewport": false, "clip": NSNull()])

      return HostToolResult("\(tab.title)  \(tab.url?.absoluteString ?? "")\n\(result["text"]?.string ?? "")\(result["truncated"]?.bool == true ? "\n(cut at \(limit) characters; read a part with ref_id or raise max_chars)" : "")")
    case .find:
      let tab = try drivenPage()
      let query = try input.text("query")
      let matches = try await tab.ask(["op": "find", "name": query, "role": ""])["matches"]?.array ?? []
      guard !matches.isEmpty else { return "Nothing visible is named \"\(query)\"." }

      return HostToolResult(matches.map { match in
        "[ref=\(match["ref"]?.int ?? 0)] \(match["role"]?.string ?? "") \"\(match["name"]?.string ?? "")\" <\(match["tag"]?.string ?? "")>\(match["inViewport"]?.bool == false ? " (offscreen)" : "")\(match["disabled"]?.bool == true ? " (disabled)" : "")"
      }.joined(separator: "\n"))
    case .getPageText:
      let tab = try drivenPage()
      let limit = input["max_chars"]?.int ?? 50000
      let result = try await tab.ask(["op": "pageText", "maxChars": limit, "format": "text", "ref": NSNull()])

      return HostToolResult("\(tab.title)  \(tab.url?.absoluteString ?? "")\n\(result["text"]?.string ?? "")\(result["truncated"]?.bool == true ? "\n(cut at \(limit) characters)" : "")")
    case .formInput:
      let tab = try drivenPage()
      let ref = try LivePage.ref(input["ref"])
      guard let value = input["value"] else { throw ToolFailure("form_input needs a value.") }

      return HostToolResult(try await tab.acting { try await tab.setControl(ref, to: value) })
    case .javascriptTool:
      let tab = try drivenPage()
      tab.driving += 1
      defer { tab.driving -= 1 }

      return HostToolResult(([try await tab.run(try input.text("text"))] + tab.takeDialogNotes()).joined(separator: "\n"))
    case .readConsoleMessages:
      let tab = try drivenPage()

      return HostToolResult(try await tab.consoleText(limit: input["limit"]?.int ?? 50, onlyErrors: input["onlyErrors"]?.bool ?? false, pattern: input["pattern"]?.string))
    case .readNetworkRequests:
      let tab = try drivenPage()
      let requestId = input["requestId"].map { $0.int ?? Int($0.string ?? "") ?? -1 }

      return HostToolResult(try await tab.requestsText(limit: input["limit"]?.int ?? 50, pattern: input["urlPattern"]?.string, id: requestId))
    case .computer:
      let tab = try drivenPage()

      return try await computer(input, in: tab)
    case .resizeWindow:
      let tab = try drivenPage()

      return HostToolResult(try resize(tab, input))
    case .fileUpload:
      let tab = try drivenPage()
      let ref = try LivePage.ref(input["ref"])
      let files = try uploadFiles(input["paths"]?.array?.compactMap(\.string) ?? [])

      return HostToolResult(try await tab.acting {
        let result = try await tab.ask(["op": "upload", "ref": ref, "files": files])
        let names = files.compactMap { $0["name"] as? String }.joined(separator: ", ")
        return result["via"]?.string == "drop" ? "Dropped \(names) on \(result["target"]?.string ?? "ref \(ref)")." : "Set \(result["target"]?.string ?? "ref \(ref)") to \(names)."
      })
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
      try viewer.livePages.load(address, in: tab)
    }

    try await tab.loaded()
    return (["Loaded \(tab.url?.absoluteString ?? address) (\(tab.title))."] + tab.takeDialogNotes()).joined(separator: "\n")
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
      let values: URLResourceValues

      do {
        values = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
      } catch {
        throw ToolFailure("\(path) could not be read: \(error.localizedDescription); nothing was uploaded.")
      }

      guard values.isRegularFile == true else { throw ToolFailure("\(path) is not a file that can be read; nothing was uploaded.") }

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

  private func startPreview(_ input: JSONValue, in conversation: ConversationController, servers: PreviewServers) async throws -> HostToolResult {
    let project = conversation.folder
    var started = ""
    let address: String

    if let configuration = input["name"]?.string {
      let server = try await servers.start(configuration, in: project) { name, command, directory, environment in
        try await self.approvePreview(name, command: command, directory: directory, environment: environment, in: conversation)
      }

      guard let url = server.url else { throw ToolFailure("\(configuration) has no preview address.") }

      started = "\(configuration) is running as \(server.id). "
      address = url.absoluteString
    } else {
      address = try input.text("url")
    }

    // A page of the same site is loaded where that site shows; anything else gets a tab of its own unless the one in front is blank.
    guard conversation.window != nil else { throw ToolFailure("This conversation's window is closed.") }
    guard let target = BrowserAddress.url(from: address, in: project) else { throw ToolFailure("\(address) is not an address.") }

    let viewer = conversation.viewer
    let tab = viewer.livePages.page(showing: target, isUsers: false)

    viewer.bring(tab)
    viewer.reveal()

    let loaded = try await load(address, in: tab, viewer: viewer)
    // Sharp at the width the transcript's card draws it.
    let thumbnail = try await tab.picture(scale: min(2, 840 / max(tab.webView.bounds.width, 1)))

    return HostToolResult("\(started)\(loaded)\nThe user sees it in the Viewer.", images: [thumbnail.image], meta: [pageAddressKey: .string(tab.url?.absoluteString ?? address)])
  }

  private func approvePreview(_ name: String, command: [String], directory: URL, environment: [String: String], in conversation: ConversationController) async throws {
    guard let window = conversation.window else { throw ToolFailure("This conversation's window is closed.") }

    let alert = NSAlert()
    alert.messageText = String(localized: .serverApproveStart(server: name))
    alert.informativeText = command.map { String(reflecting: $0) }.joined(separator: " ") + "\n\n" + directory.path

    if !environment.isEmpty {
      alert.informativeText += "\n\n" + String(localized: .serverEnvironmentOverrides(variables: environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")))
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
        guard name != BrowserTools.Tool.browserBatch.rawValue else { throw ToolFailure("A batch cannot hold another batch.") }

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
