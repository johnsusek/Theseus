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
  private unowned let runtime: AppletRuntime
  private var windows: [ContextWindow] = []
  private let asks = AppletAsk()

  init(runtime: AppletRuntime) { self.runtime = runtime }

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
      runtime.loadedApplet(at: folder.path)?.input.forget(window: known.id)
      runner.closeWindow(id: known.id)
    }
  }

  /// Answers a context's request from a view of the applet in `folder` shown in the window with id `windowId`. The folder is the one
  /// the request's runner holds, never one the runner names.
  func answer(folder: String, windowId: String, request encoded: Data) async throws -> Data {
    let request = try JSONDecoder().decode(ContextRequest.self, from: encoded)
    guard let loaded = runtime.loadedApplet(at: folder), runtime.trust.mayServe(loaded.folder) else { throw ToolFailure("The applet is not running.") }

    // Read the grants from the approved manifest.
    if let needed = request.capability {
      guard runtime.trust.grants(of: loaded.folder).capabilities.contains(needed) else { throw ToolFailure("\(loaded.name) was not granted \(needed.rawValue).") }
    }

    guard let window = windows.first(where: { $0.id == windowId })?.window, AppletRuntime.isInScope(loaded.folder, project: window.project) else { throw ToolFailure("The applet's window has closed.") }

    if request.needsInput, !loaded.input.take(window: windowId) {
      throw ToolFailure("Interact with this applet before it can copy text, add to the prompt, send to Claude, pick files or open a link or tab.")
    }

    let conversation = window.current
    let generation = loaded.generation

    if request.needsInput { try runtime.requireCurrent(loaded, generation: generation) }

    if let sheet = try ConsentSheet(request: request, applet: loaded.name, conversation: conversation?.conversationTitle) {
      guard let parent = window.window else { throw ToolFailure("The applet's window has closed.") }
      guard !loaded.isAskingForConsent else { throw ToolFailure("This applet already has a question open.") }

      let session = conversation?.session
      loaded.isAskingForConsent = true
      defer { loaded.isAskingForConsent = false }

      guard await sheet.ask(in: parent) else { throw ToolFailure("The user cancelled the applet's request.") }

      try runtime.requireCurrent(loaded, generation: generation)
      guard windows.contains(where: { $0.id == windowId && $0.window === window }), window.window === parent,
            window.current === conversation, conversation?.session === session else { throw ToolFailure("The destination conversation changed.") }
    }

    switch request {
    case .insertIntoPrompt(let text):
      guard let conversation else { throw ToolFailure("The window shows no conversation.") }
      guard conversation.edit == nil, conversation.rewinding == nil else { throw ToolFailure("The user is editing an earlier prompt in the conversation.") }
      guard conversation.content.prompt.draft.utf8.count + text.utf8.count <= 64 << 10 else { throw ToolFailure("The applet cannot extend the draft past 64 KB.") }

      conversation.content.prompt.draft += text
    case .sendToClaude(let text):
      try runtime.watchers.send(text, from: loaded)
    case .open(let url):
      window.viewer.show(.page(url.absoluteString))
    case .openTab(let id):
      guard let tab = loaded.contents?.tabs.first(where: { $0.id == id }) else { throw ToolFailure("The applet has no tab with the id \(id).") }

      window.viewer.show(runtime.address(of: loaded.folder, mount: tab.id), title: tab.title.isEmpty ? loaded.name : tab.title)
    case .ask(let prompt):
      return try JSONEncoder().encode(try await asks.ask(prompt, for: loaded.folder) { try runtime.trust.spendAsk(by: loaded) })
    case .copy(let text):
      copyToPasteboard(text)
    case .pickFiles(let types, let multiple):
      guard let sheetWindow = window.viewer.window else { throw ToolFailure("The applet's window has closed.") }

      let files = try await AppletFiles.pick(types: types, multiple: multiple, for: loaded, on: sheetWindow)
      let encoded = try await PickedFile.encode(files)
      try runtime.requireCurrent(loaded, generation: generation)
      return encoded
    }

    return Data("null".utf8)
  }
}
