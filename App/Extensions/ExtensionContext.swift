import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// A project window as the extension runner knows it: an id that scenes in the window carry, and the state last sent for it.
@MainActor
final class ExtensionWindowMirror {
  let id = UUID().uuidString
  weak var window: ProjectWindowController?
  var sent: WindowSnapshot?

  init(window: ProjectWindowController) { self.window = window }
}

/// The Theseus side of every extension's `TheseusContext`: the windows mirrored in the runner, and the answers to what contexts ask.
extension ExtensionLoader {
  /// The id the runner knows the window by, which starts mirroring the window there on first use.
  func windowId(for window: ProjectWindowController) -> String {
    if let mirror = mirrors.first(where: { $0.window === window }) { return mirror.id }

    let mirror = ExtensionWindowMirror(window: window)

    mirrors.append(mirror)
    keepCurrent(mirror) { [weak self] mirror in self?.sync(mirror) }
    return mirror.id
  }

  /// Sends the window's state when it changed. Reading it here is what keeps the mirror current.
  private func sync(_ mirror: ExtensionWindowMirror) {
    guard mirrors.contains(where: { $0 === mirror }), let window = mirror.window else { return }

    let snapshot = window.extensionSnapshot
    guard snapshot != mirror.sent, runnerIsConnected else { return }

    do {
      sendWindow(mirror.id, try JSONEncoder().encode(snapshot))
      mirror.sent = snapshot
    } catch {
      log.error("Window state for extensions not encoded: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// A new runner has none of the windows, so each is sent again.
  func resendWindows() {
    for mirror in mirrors {
      mirror.sent = nil
      sync(mirror)
    }
  }

  func forgetWindow(_ window: ProjectWindowController) {
    guard let mirror = mirrors.first(where: { $0.window === window }) else { return }

    mirrors.removeAll { $0 === mirror }
    sendWindow(mirror.id, nil)
  }

  /// Answers a context's request from a view of the extension in `folder` shown in the window with id `windowId`.
  func answer(folder: String, windowId: String, request encoded: Data) async throws -> Data {
    let request = try JSONDecoder().decode(ContextRequest.self, from: encoded)
    guard let loaded = loadedExtension(at: folder), approval(of: loaded.folder) == .on else { throw ToolFailure("The artifact is not running.") }
    guard let window = mirrors.first(where: { $0.id == windowId })?.window else { throw ToolFailure("The artifact's window has closed.") }

    // Running means the manifest is the approved one, so what it declares now is what was granted.
    if let needed = request.capability {
      guard let capability = AppCapability(rawValue: needed), try LocalArtifact.read(loaded.folder).manifest.grants.allows(capability) else { throw ToolFailure("\(loaded.name) did not declare \(needed).") }
    }

    let app = window.app

    switch request {
    case .transcript(let id):
      let session = try window.extensionSession(id)

      try await app.workspace.loadHistory(session)
      return try JSONEncoder().encode(Self.messages(session.transcript))
    case .send(let prompt, let id):
      let session = try window.extensionSession(id)

      if app.conversation(for: session) == nil { app.showConversation(session, in: window) }

      guard let conversation = app.conversation(for: session) else { throw ToolFailure("The conversation \(id) could not be opened.") }

      conversation.send(prompt)
    case .startConversation(let prompt):
      window.newConversation(nil)
      window.current?.send(prompt)
    case .insertIntoPrompt(let text):
      guard let conversation = window.current else { throw ToolFailure("The window shows no conversation.") }

      conversation.content.prompt.draft += text
    case .open(let url):
      guard url.isFileURL || ["http", "https"].contains(url.scheme?.lowercased()) else { throw ToolFailure("open(_:) takes a file URL or an http or https address.") }

      window.current?.showInViewer(url.isFileURL ? .file(url) : .page(url.absoluteString))
    case .openTab(let id):
      guard let tab = loaded.contents?.tabs.first(where: { $0.id == id }) else { throw ToolFailure("The artifact has no tab with the id \(id).") }

      window.current?.viewer.show(address(of: loaded.folder, mount: tab.id), title: tab.title.isEmpty ? loaded.name : tab.title)
    case .showList(let id):
      guard loaded.lists.contains(where: { $0.id == id }) else { throw ToolFailure("The artifact has no sidebar list with the id \(id).") }

      window.split.showSidebar(.extensionList(address(of: loaded.folder, mount: id)))
    }

    return Data("null".utf8)
  }

  /// The transcript as messages: each prompt, then what Claude wrote and the tools it used until the next prompt.
  private static func messages(_ transcript: Transcript) -> [TheseusMessage] {
    var messages: [TheseusMessage] = []

    for turn in transcript.turns {
      if let prompt = turn.prompt { messages.append(TheseusMessage(role: .user, text: prompt.text)) }

      var reply = TheseusMessage(role: .assistant, text: "")

      for item in turn.items {
        switch item.content {
        case .text(let text):
          reply.text += reply.text.isEmpty ? text : "\n\n" + text
        case .toolCall(let id):
          guard let call = transcript.toolCall(id) else { continue }

          reply.toolUses.append(TheseusToolUse(name: call.name, input: Self.json(call.input), result: call.result?.text))
        case .prompt(let blocks, _, _):
          if !reply.text.isEmpty || !reply.toolUses.isEmpty { messages.append(reply) }

          reply = TheseusMessage(role: .assistant, text: "")
          messages.append(TheseusMessage(role: .user, text: blocks.text))
        default:
          break
        }
      }

      if !reply.text.isEmpty || !reply.toolUses.isEmpty { messages.append(reply) }
    }

    return messages
  }

  private static func json(_ value: JSONValue) -> String {
    do {
      return String(decoding: try value.encoded(), as: UTF8.self)
    } catch {
      log.error("Tool input not encoded for an extension: \(error.localizedDescription, privacy: .public)")
      return "null"
    }
  }
}

extension ProjectWindowController {
  /// The project, its conversations and the one shown, as extensions see them.
  var extensionSnapshot: WindowSnapshot {
    let sessions = (workspaceProject?.rootSessions ?? []).filter { $0.agent == nil && !$0.isArchived }.sorted { $0.updatedAt > $1.updatedAt }
    let conversations = sessions.map { TheseusConversation(id: $0.id, title: $0.rowTitle, lastActivity: $0.updatedAt, isRunning: $0.activityState != .idle) }

    return WindowSnapshot(project: TheseusProject(name: projectName, folder: project), conversations: conversations, current: current?.session?.id)
  }

  /// A conversation of this window's project by its id.
  func extensionSession(_ id: String) throws -> Session {
    guard let session = workspaceProject?.sessions.first(where: { $0.id == id }) else { throw ToolFailure("The project has no conversation with the id \(id).") }

    return session
  }
}
