import AppKit
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import ToolPages
import UniformTypeIdentifiers

/// Runs the browser tools for one session, against the Viewer of the window that session is open in. A conversation off screen opens
/// its tabs behind the one selected, and its tools act on the tab they last used when they name none.
@MainActor
final class BrowserToolbox {
  private weak var session: Session?
  private weak var services: AppServices?

  init(session: Session, services: AppServices) {
    self.session = session
    self.services = services
  }

  func run(_ name: String, _ input: JSONValue) async throws -> HostToolResult {
    guard let session, let services, let conversation = services.windows.conversation(for: session) else { throw ToolFailure("This conversation's window is closed, and its Viewer with it.") }

    let viewer = conversation.viewer
    let isFront = conversation.isShown
    let tabId = input["tabId"]?.string ?? input["tabId"]?.int.map(String.init)

    func drivenPage() throws -> LivePage {
      let tab = try viewer.livePages.page(tabId, for: conversation)

      viewer.drive(tab, for: conversation)
      return tab
    }

    try PageTools.checkCounts(input)

    if let preview = PreviewTools.Tool(rawValue: name) { return try await PreviewTools.run(preview, input, in: conversation, servers: services.previewServers) }

    guard let tool = BrowserTools.Tool(rawValue: name) else { throw ToolFailure("The browser has no tool named \(name).") }

    // An applet's tab takes the tools that act on a tab itself.
    if BrowserTools.tabTools.contains(tool), let page = viewer.appletTab(tabId, for: conversation) {
      viewer.drive(page, for: conversation)
      services.applets.watchers.start(page.loaded.folder, by: session)

      return try await services.applets.watchers.reporting(to: session) { try await page.run(tool, input) }
    }

    if BrowserTools.tabTools.contains(tool), tool != .navigate, tabId == nil, isFront, viewer.shownMod != nil {
      throw ToolFailure("The tab in front is a mod's pane, which the browser tools can't reach in this version.")
    }

    switch tool {
    case .browserBatch:
      return try await batch(input["actions"]?.array ?? [])
    case .tabsContext:
      let frontApplet = viewer.appletTab(nil, for: conversation)
      let front = viewer.frontPage(for: conversation)
      let appletTabs = viewer.appletPages.loaded.map { "\($0.id)\($0 === frontApplet ? " (in front)" : "")  \($0.toolLabel) (applet tab)" }
      let lines = viewer.livePages.loaded.map { "\($0.id)\($0 === front ? " (in front)" : "")  \($0.title)  \($0.url?.absoluteString ?? "")" } + appletTabs
      return HostToolResult("The Viewer is \(viewer.isVisible ? "on screen" : "hidden").\n" + (lines.isEmpty ? "No tabs." : "tabId  title  address\n" + lines.joined(separator: "\n")))
    case .tabsCreate:
      let tab = viewer.openPage(isUsers: false, selecting: isFront)

      viewer.drive(tab, for: conversation)

      if isFront { viewer.show() }

      guard let address = input["url"]?.string else { return "Opened tab \(tab.id)." }

      return HostToolResult("Opened tab \(tab.id). " + (try await Self.load(address, in: tab, viewer: viewer, for: conversation)))
    case .tabsSelect:
      if let page = tabId.flatMap(viewer.appletPages.page(withId:)) {
        viewer.present(page.itemId, selecting: isFront)
      } else {
        let page = try viewer.livePages.page(tabId, for: conversation)

        conversation.viewerFollower.page = page
        viewer.bring(page, selecting: isFront)
      }

      if isFront { viewer.show() }

      return "Tab \(tabId ?? "") is in front."
    case .tabsClose:
      if let page = tabId.flatMap(viewer.appletPages.page(withId:)) { viewer.closeTab(page.itemId) } else { viewer.close(try viewer.livePages.page(tabId, for: conversation)) }

      return "Closed tab \(tabId ?? "")."
    case .navigate:
      // The Viewer comes on screen with its first tab; after that the user decides whether it shows. A conversation off screen with no
      // tab of its own gets one.
      let isFirst = isFront ? viewer.livePages.loaded.isEmpty : tabId == nil && viewer.frontPage(for: conversation) == nil
      let tab = isFirst ? viewer.openPage(isUsers: false, selecting: isFront) : try viewer.livePages.page(tabId, for: conversation)

      if isFirst, isFront { viewer.show() }

      return HostToolResult(try await Self.load(try input.string("url"), in: tab, viewer: viewer, for: conversation))
    case .javascriptTool:
      let tab = try drivenPage()
      tab.driving += 1
      defer { tab.driving -= 1 }

      return HostToolResult(([try await tab.run(try input.string("text"))] + tab.takeDialogNotes()).joined(separator: "\n"))
    case .readNetworkRequests:
      let tab = try drivenPage()
      let requestId = input["requestId"].map { $0.int ?? Int($0.string ?? "") ?? -1 }

      return HostToolResult(try await tab.requestsText(limit: input["limit"]?.int ?? 50, pattern: input["urlPattern"]?.string, id: requestId))
    case .resizeWindow:
      let tab = try drivenPage()

      return HostToolResult(try resize(tab, input))
    case .fileUpload:
      let tab = try drivenPage()
      let ref = try PageTools.ref(input["ref"])
      let files = try uploadFiles(input["paths"]?.array?.compactMap(\.string) ?? [])

      return HostToolResult(try await tab.acting {
        let result = try await tab.ask(["op": "upload", "ref": ref, "files": files])
        let names = files.compactMap { $0["name"] as? String }.joined(separator: ", ")
        return result["via"]?.string == "drop" ? "Dropped \(names) on \(result["target"]?.string ?? "ref \(ref)")." : "Set \(result["target"]?.string ?? "ref \(ref)") to \(names)."
      })
    default:
      return try await PageTools.run(tool, input, on: try drivenPage())
    }
  }

  /// Loads an address, or moves through the tab's history, and waits for the page.
  static func load(_ address: String, in tab: LivePage, viewer: Viewer, for conversation: ConversationController) async throws -> String {
    viewer.drive(tab, for: conversation)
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
