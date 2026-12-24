import AppKit
import TheseusCore

/// What an applet's code asks of its host through `theseus`: links, fetches, questions to Claude, the clipboard, its attachments and its
/// Claude panel's prompt. An applet in the Dock has no project window, so the calls that act on one are refused.
extension DockHost {
  /// The largest thumbnail an applet gets back.
  private static let thumbnailLimit = 1 << 20
  /// The HID events that count as the person using the applet. Events the applet's code posts in its own process never reach the HID
  /// system's state.
  private static let inputEvents: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]

  /// Whether the applet may add to its panel's prompt: it is the frontmost app, and the person clicked or typed within the last second.
  nonisolated static func mayInsert(applet: String, frontmost: String?, secondsSinceInput: Double) -> Bool {
    frontmost == AppletBundle.identifier(for: applet) && secondsSinceInput <= 1
  }

  /// Answers a request from the applet's own process, whatever applet the request names.
  func answer(_ applet: DockApplet, request encoded: Data) async throws -> Data {
    let request = try JSONDecoder().decode(ContextRequest.self, from: encoded)
    guard decisions.mayServe(applet.folder) else { throw ToolFailure("The applet is not running.") }

    let name = name(of: applet)

    if let needed = request.capability {
      guard grants(of: applet).capabilities.contains(needed) else { throw ToolFailure("\(name) was not granted \(needed.rawValue).") }
    }

    switch request {
    case .insertIntoPrompt(let text):
      let idle = Self.inputEvents.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
      guard Self.mayInsert(applet: applet.id, frontmost: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, secondsSinceInput: idle) else {
        throw ToolFailure("Interact with this applet before it can add to the prompt.")
      }
      guard let conversations else { throw ToolFailure("The applet's Claude panel is not ready.") }

      try conversations.insertIntoPrompt(text, in: applet.folder)
    case .openTab, .showList:
      throw ToolFailure("\(name) runs in its own process, which has no project window, tabs or sidebar lists.")
    case .openWindow:
      throw ToolFailure("\(name)'s process opens its own windows.")
    case .open(let url):
      try await open(url, for: applet, named: name)
    case .thumbnail(let path, let size):
      let attachments = AppletAttachments(folder: applet.folder)
      let data = try await Task.detached { try attachments.thumbnail(of: path, size: size) }.value
      guard data.count <= Self.thumbnailLimit else { throw ToolFailure("The thumbnail of \(path) is larger than 1 MB.") }

      return try JSONEncoder().encode(data)
    case .trashAttachment(let path):
      try AppletAttachments(folder: applet.folder).trash(path)
      await sendAttachments(applet)
    case .fetch(let call):
      let response = try await fetcher(for: applet).fetch(call.url, method: call.method, headers: call.headers, body: call.body)

      return try JSONEncoder().encode(TheseusResponse(status: response.status, headers: response.headers, body: response.body))
    case .ask(let prompt):
      return try JSONEncoder().encode(try await asks.ask(prompt, for: applet.folder) { try spendAsk(by: applet) })
    case .copy(let text):
      guard text.utf8.count <= RunnerContents.clipboardLimit else { throw ToolFailure("Copied text is larger than 64 KB.") }

      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }

    return Data("null".utf8)
  }

  /// The agent cannot tell when the person last used the applet, so a link shows its full address first, and then opens in the default
  /// browser.
  private func open(_ url: URL, for applet: DockApplet, named name: String) async throws {
    guard ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw ToolFailure("An applet's open(_:) takes an http or https address.") }
    guard url.absoluteString.utf8.count <= 2048 else { throw ToolFailure("open(_:) takes addresses of at most 2,048 bytes.") }
    guard !applet.askingToOpenLink else { throw ToolFailure("This applet already has a link question open.") }

    applet.askingToOpenLink = true
    defer { applet.askingToOpenLink = false }

    var icon: URL?

    do {
      icon = try AppletBundle.record(of: applet.folder)?.bundleURL.appending(path: "Contents/Resources/AppIcon.icns")
    } catch {
      log.error("Bundle record of applet \(applet.id, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
    }

    guard await LinkConsent.ask(AppletHostText.linkQuestion(name: name), detail: url.absoluteString, icon: icon) else { throw ToolFailure("The user did not open \(url.absoluteString).") }

    NSWorkspace.shared.open(url)
  }

  /// The applet's fetcher, with the hosts it was granted.
  private func fetcher(for applet: DockApplet) -> AppletFetcher {
    let hosts = grants(of: applet).hosts

    if let held = fetchers[applet.id], held.hosts == hosts { return held.fetcher }

    let fetcher = AppletFetcher(hosts: hosts)

    fetchers[applet.id] = (hosts, fetcher)
    return fetcher
  }

  /// Counts one `ask` call against the applet's `ArtifactRegistry.dailyAsks` for today, saved so a restart does not reset it. A refused
  /// call edits nothing.
  private func spendAsk(by applet: DockApplet) throws -> ArtifactRegistry.AskOutcome {
    let now = Date.now
    var outcome = try decisions.askOutcome(by: applet.folder, on: now)
    guard outcome == .counted else { return outcome }
    guard decisions.edit({ outcome = $0.spendAsk(by: applet.folder, on: now) }) else { throw ToolFailure(decisions.notice ?? "The applet's record could not be saved.") }

    return outcome
  }
}
