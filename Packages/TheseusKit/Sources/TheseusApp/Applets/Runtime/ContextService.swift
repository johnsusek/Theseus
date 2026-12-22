import AppKit
import TheseusCore
import TheseusUI

/// A project window as the runners know it, by an id that scenes in the window carry.
@MainActor
final class ContextWindow {
  let id = UUID().uuidString
  weak var window: ProjectWindowController?

  init(window: ProjectWindowController) { self.window = window }
}

/// The Theseus side of every applet's `TheseusContext`: the ids of the windows applets show in, and the answers to what contexts ask.
@MainActor
final class ContextService {
  /// The largest thumbnail an applet gets back.
  private static let thumbnailLimit = 1 << 20

  private unowned let runtime: AppletRuntime
  private var windows: [ContextWindow] = []
  /// Each applet's fetches, by folder, made again when its approved hosts change.
  private var fetchers: [String: (hosts: [String], fetcher: AppletFetcher)] = [:]
  private let asks: AppletAsk

  init(runtime: AppletRuntime) {
    self.runtime = runtime
    asks = AppletAsk(trust: runtime.trust)
  }

  /// The id the runners know the window by, made on first use.
  func windowId(for window: ProjectWindowController) -> String {
    if let known = windows.first(where: { $0.window === window }) { return known.id }

    let known = ContextWindow(window: window)

    windows.append(known)
    return known.id
  }

  func forgetWindow(_ window: ProjectWindowController) {
    guard let known = windows.first(where: { $0.window === window }) else { return }

    windows.removeAll { $0 === known }

    for (runner, folder) in runtime.pool.busy {
      runtime.loadedApplet(at: folder.path)?.lastInput[known.id] = nil
      runner.closeWindow(id: known.id)
    }
  }

  /// Answers a context's request from a view of the applet in `folder` shown in the window with id `windowId`. The folder is the one
  /// the request's runner holds, never one the runner names. An applet in its own process has no project window.
  func answer(folder: String, windowId: String, request encoded: Data) async throws -> Data {
    let request = try JSONDecoder().decode(ContextRequest.self, from: encoded)
    guard let loaded = runtime.loadedApplet(at: folder), runtime.trust.mayServe(loaded.folder) else { throw ToolFailure("The applet is not running.") }

    // Running means the manifest is the approved one, so what it declares now is what was granted.
    if let needed = request.capability {
      guard runtime.trust.grants(of: loaded.folder).capabilities.contains(where: { $0.rawValue == needed.rawValue }) else { throw ToolFailure("\(loaded.name) was not granted \(needed.rawValue).") }
    }

    let window: ProjectWindowController?

    if runtime.isAppletConnected(loaded.folder) {
      window = nil
    } else {
      guard let shown = windows.first(where: { $0.id == windowId })?.window, AppletRuntime.isInScope(loaded.folder, project: shown.project) else { throw ToolFailure("The applet's window has closed.") }

      switch request {
      case .copy, .insertIntoPrompt, .open, .openTab, .showList:
        guard let input = loaded.lastInput.removeValue(forKey: windowId), input.duration(to: .now) <= .seconds(1) else {
          throw ToolFailure("Interact with this applet before it can copy text, add to the prompt or open a link, tab or list.")
        }
      default:
        break
      }

      window = shown
    }

    let projectWindow = { () throws -> ProjectWindowController in
      guard let window else { throw ToolFailure("\(loaded.name) runs in its own process, which has no project window, prompt, tabs or sidebar lists.") }

      return window
    }

    switch request {
    case .insertIntoPrompt(let text):
      let window = try projectWindow()
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolFailure("insertIntoPrompt(_:) takes text that is not blank.") }
      guard let conversation = window.current else { throw ToolFailure("The window shows no conversation.") }
      guard conversation.edit == nil, conversation.rewinding == nil else { throw ToolFailure("The user is editing an earlier prompt in the conversation.") }
      guard conversation.content.prompt.draft.utf8.count + text.utf8.count <= 64 << 10 else {
        throw ToolFailure("The applet cannot extend the draft past 64 KB.")
      }

      conversation.content.prompt.draft += text
    case .open(let url):
      guard let window else { return try openInBrowser(url, for: loaded) }
      guard ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw ToolFailure("open(_:) takes an http or https address.") }
      guard url.absoluteString.utf8.count <= 2048 else { throw ToolFailure("open(_:) takes addresses of at most 2,048 bytes.") }
      guard try await mayOpen(url, for: loaded, in: window) else { throw ToolFailure("The user did not open \(url.absoluteString).") }

      window.current?.showInViewer(.page(url.absoluteString))
    case .openTab(let id):
      let window = try projectWindow()
      guard let tab = loaded.contents?.tabs.first(where: { $0.id == id }) else { throw ToolFailure("The applet has no tab with the id \(id).") }

      window.current?.viewer.show(runtime.address(of: loaded.folder, mount: tab.id), title: tab.title.isEmpty ? loaded.name : tab.title)
    case .showList(let id):
      let window = try projectWindow()
      guard loaded.lists.contains(where: { $0.id == id }) else { throw ToolFailure("The applet has no sidebar list with the id \(id).") }

      window.split.showSidebar(.appletList(runtime.address(of: loaded.folder, list: id)))
    case .openWindow:
      _ = try projectWindow()
      throw ToolFailure("An applet shown in Theseus has no windows.")
    case .thumbnail, .trashAttachment:
      guard window == nil else { throw ToolFailure("An applet shown in Theseus has no attachments.") }

      return try await answerAttachment(request, loaded)
    case .fetch(let call):
      let response = try await fetcher(for: loaded.folder).fetch(call.url, method: call.method, headers: call.headers, body: call.body)

      return try JSONEncoder().encode(TheseusResponse(status: response.status, headers: response.headers, body: response.body))
    case .ask(let prompt):
      return try JSONEncoder().encode(try await asks.ask(prompt, for: loaded))
    case .copy(let text):
      guard text.utf8.count <= RunnerContents.clipboardLimit else { throw ToolFailure("Copied text is larger than 64 KB.") }

      copyToPasteboard(text)
    }

    return Data("null".utf8)
  }

  /// An applet's process has no project window and Theseus cannot tell when the person last used it, so a link it opens shows its full
  /// address first, and then opens in the default browser.
  private func openInBrowser(_ url: URL, for loaded: LoadedApplet) throws -> Data {
    guard ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw ToolFailure("An applet's open(_:) takes an http or https address.") }
    guard url.absoluteString.utf8.count <= 2048 else { throw ToolFailure("open(_:) takes addresses of at most 2,048 bytes.") }
    guard !loaded.askingToOpenLink else { throw ToolFailure("This applet already has a link question open.") }

    loaded.askingToOpenLink = true
    defer { loaded.askingToOpenLink = false }

    let opening = ConsentSheet.ask(String(localized: .appletLinkQuestion(name: loaded.name)), detail: url.absoluteString, confirm: String(localized: .appletApprovalOpen))
    guard opening else { throw ToolFailure("The user did not open \(url.absoluteString).") }

    NSWorkspace.shared.open(url)
    return Data("null".utf8)
  }

  /// An applet the user vouched for opens links without a question. Any other applet's link shows its full address first, since the address
  /// can carry anything the applet read.
  private func mayOpen(_ url: URL, for loaded: LoadedApplet, in window: ProjectWindowController) async throws -> Bool {
    guard !runtime.trust.isVouched(loaded.folder) else { return true }
    guard let sheetWindow = window.window else { throw ToolFailure("The applet's window has closed.") }
    guard !loaded.askingToOpenLink else { throw ToolFailure("This applet already has a link question open.") }

    loaded.askingToOpenLink = true
    defer { loaded.askingToOpenLink = false }

    return await ConsentSheet.ask(String(localized: .appletLinkQuestion(name: loaded.name)), detail: url.absoluteString, confirm: String(localized: .appletApprovalOpen), in: sheetWindow)
  }

  /// The applet's fetcher, with the hosts its approved manifest lists.
  private func fetcher(for folder: URL) -> AppletFetcher {
    let path = ArtifactRegistry.key(for: folder)
    let hosts = runtime.trust.grants(of: folder).hosts

    if let held = fetchers[path], held.hosts == hosts { return held.fetcher }

    let fetcher = AppletFetcher(hosts: hosts)
    fetchers[path] = (hosts, fetcher)
    return fetcher
  }

  /// Drops the fetcher of an applet whose library entry was forgotten.
  func forget(_ path: String) { fetchers[path] = nil }

  /// `AttachmentImage`'s thumbnails and `trash(attachment:)`.
  private func answerAttachment(_ request: ContextRequest, _ loaded: LoadedApplet) async throws -> Data {
    let attachments = AppletAttachments(folder: loaded.folder)

    switch request {
    case .thumbnail(let path, let size):
      let data = try await Task.detached { try attachments.thumbnail(of: path, size: size) }.value
      guard data.count <= Self.thumbnailLimit else { throw ToolFailure("The thumbnail of \(path) is larger than 1 MB.") }

      return try JSONEncoder().encode(data)
    case .trashAttachment(let path):
      try attachments.trash(path)
      await runtime.sendAttachments(loaded.folder)
      return Data("null".utf8)
    default:
      throw ToolFailure("\(loaded.name) asked for something that is not an attachment.")
    }
  }
}
