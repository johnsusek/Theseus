import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// A project window as the runners know it: an id that scenes in the window carry, and the state last sent to each runner.
@MainActor
final class ExtensionWindowMirror {
  let id = UUID().uuidString
  weak var window: ProjectWindowController?
  /// The snapshot each runner slot last got.
  var sent: [Int: WindowSnapshot] = [:]

  init(window: ProjectWindowController) { self.window = window }
}

@MainActor
final class ExtensionConversationBudget {
  private var turns: [ContinuousClock.Instant] = []
  private var inserts: [ContinuousClock.Instant] = []
  private weak var lastConversation: ConversationController?
  private weak var lastSession: Session?

  func admitTurn() throws {
    let now = ContinuousClock.now
    turns.removeAll { $0.duration(to: now) >= .seconds(600) }

    guard turns.count < 3, turns.last.map({ $0.duration(to: now) >= .seconds(30) }) ?? true else {
      throw ToolFailure("The app can send one prompt every 30 seconds and three every 10 minutes.")
    }

    let session = lastConversation?.session ?? lastSession
    guard lastConversation?.sent.isEmpty ?? true, (session?.activityState ?? .idle) == .idle else {
      throw ToolFailure("Wait for the app's previous prompt to finish.")
    }
  }

  func recordTurn(in conversation: ConversationController) {
    let now = ContinuousClock.now
    turns.append(now)
    lastConversation = conversation
    lastSession = conversation.session

    if lastSession == nil, let sending = conversation.sending {
      Task { [weak self] in
        await sending.value

        if self?.turns.last == now { self?.lastSession = conversation.session }
      }
    }
  }

  func admitInsert() throws {
    let now = ContinuousClock.now
    inserts.removeAll { $0.duration(to: now) >= .seconds(60) }
    guard inserts.count < 10 else { throw ToolFailure("The app can add to a prompt ten times per minute.") }

    inserts.append(now)
  }

  static func checkText(_ text: String) throws {
    guard text.utf8.count <= 64 << 10, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ToolFailure("The app's prompt must contain between 1 byte and 64 KB of text.")
    }
  }
}

/// The Theseus side of every artifact's `TheseusContext`: the windows mirrored in the runners, and the answers to what contexts ask.
@MainActor
final class ContextService {
  /// The largest thumbnail an app gets back.
  private static let thumbnailLimit = 1 << 20

  private unowned let runtime: ArtifactRuntime
  /// The windows whose state the runners mirror for artifacts' contexts.
  private var mirrors: [ExtensionWindowMirror] = []
  private var conversationBudgets: [String: ExtensionConversationBudget] = [:]
  /// Each app's fetches, by folder, made again when its approved hosts change.
  private var fetchers: [String: (hosts: [String], fetcher: AppFetcher)] = [:]
  private let asks = AppAsk()

  /// Owns the runtime that owns this, so it is held unowned.
  private unowned let services: AppServices

  init(runtime: ArtifactRuntime, services: AppServices) {
    self.runtime = runtime
    self.services = services
  }

  /// The id the runners know the window by, which starts mirroring the window there on first use.
  func windowId(for window: ProjectWindowController) -> String {
    if let mirror = mirrors.first(where: { $0.window === window }) { return mirror.id }

    let mirror = ExtensionWindowMirror(window: window)

    mirrors.append(mirror)
    keepCurrent(mirror) { [weak self] mirror in self?.sync(mirror) }
    return mirror.id
  }

  /// Sends the window's state where it changed, to each runner whose artifact declared `conversations` and belongs to the window. Other
  /// runners never get the project or its conversations. Reading the state here is what keeps the mirror current.
  private func sync(_ mirror: ExtensionWindowMirror, only slot: Int? = nil) {
    guard mirrors.contains(where: { $0 === mirror }), let window = mirror.window else { return }

    let snapshot = window.extensionSnapshot
    let recipients = runtime.pool.busy.filter { runner, folder in
      (slot == nil || runner.slot == slot) && runner.isConnected && mirror.sent[runner.slot] != snapshot
        && ArtifactRuntime.isInScope(folder, project: window.project) && runtime.trust.grants(of: folder).allows(.conversations)
    }
    guard !recipients.isEmpty else { return }

    let encoded: Data

    do {
      encoded = try JSONEncoder().encode(snapshot)
    } catch {
      return log.error("Window state for artifacts not encoded: \(error.localizedDescription, privacy: .public)")
    }

    for (runner, _) in recipients {
      runner.setWindow(id: mirror.id, snapshot: encoded)
      mirror.sent[runner.slot] = snapshot
    }
  }

  /// A new runner, or one whose artifact's grants changed, gets the windows it may see again.
  func resendWindows(slot: Int) {
    for mirror in mirrors {
      mirror.sent[slot] = nil
      sync(mirror, only: slot)
    }
  }

  func forgetWindow(_ window: ProjectWindowController) {
    guard let mirror = mirrors.first(where: { $0.window === window }) else { return }

    mirrors.removeAll { $0 === mirror }

    for (runner, folder) in runtime.pool.busy {
      runtime.loadedExtension(at: folder.path)?.lastInput[mirror.id] = nil
      runner.setWindow(id: mirror.id, snapshot: nil)
    }
  }

  /// Answers a context's request from a view of the artifact in `folder` shown in the window with id `windowId`. The folder is the one
  /// the request's runner holds, never one the runner names. An app in its own process has no project window.
  func answer(folder: String, windowId: String, request encoded: Data) async throws -> Data {
    let request = try JSONDecoder().decode(ContextRequest.self, from: encoded)
    guard let loaded = runtime.loadedExtension(at: folder), runtime.trust.approval(of: loaded.folder) == .on else { throw ToolFailure("The artifact is not running.") }

    // Running means the manifest is the approved one, so what it declares now is what was granted. The kit's capability is the twin
    // of TheseusCore's by name.
    if let needed = request.capability {
      guard runtime.trust.grants(of: loaded.folder).capabilities.contains(where: { $0.rawValue == needed.rawValue }) else { throw ToolFailure("\(loaded.name) was not granted \(needed.rawValue).") }
    }

    let window: ProjectWindowController?

    if runtime.isAppConnected(loaded.folder) {
      window = nil
    } else {
      guard let shown = mirrors.first(where: { $0.id == windowId })?.window, ArtifactRuntime.isInScope(loaded.folder, project: shown.project) else { throw ToolFailure("The artifact's window has closed.") }

      switch request {
      case .copy, .open, .openConversation, .openTab, .showList:
        guard let input = loaded.lastInput.removeValue(forKey: windowId), input.duration(to: .now) <= .seconds(1) else {
          throw ToolFailure("Interact with this app before it can copy text or open a link, tab or list.")
        }
      default:
        break
      }

      window = shown
    }

    let projectWindow = { () throws -> ProjectWindowController in
      guard let window else { throw ToolFailure("\(loaded.name) runs as an app, which has no project window, conversations, tabs or sidebar lists.") }

      return window
    }

    switch request {
    case .transcript(let id):
      let window = try projectWindow()
      let session = try window.extensionSession(id)

      let transcript = try await services.workspace.transcriptSnapshot(session)
      return try JSONEncoder().encode(Self.messages(transcript))
    case .send(let prompt, let id):
      let window = try projectWindow()
      let windows = services.windows
      try ExtensionConversationBudget.checkText(prompt)
      guard !id.isEmpty, id.utf8.count <= 128 else { throw ToolFailure("The app sent an invalid conversation id.") }

      let session = try window.extensionSession(id)
      let budget = conversationBudget(for: loaded.folder)
      try budget.admitTurn()
      guard session.activityState == .idle else { throw ToolFailure("Wait for the conversation to become idle before sending a prompt.") }

      if windows.conversation(for: session) == nil { windows.showConversation(session, in: window) }

      guard let conversation = windows.conversation(for: session) else { throw ToolFailure("The conversation \(id) could not be opened.") }

      guard conversation.sent.isEmpty else { throw ToolFailure("The conversation already has a prompt waiting to send.") }
      guard conversation.edit == nil, conversation.rewinding == nil else { throw ToolFailure("The user is editing an earlier prompt in the conversation.") }

      conversation.send(prompt)
      budget.recordTurn(in: conversation)
    case .startConversation(let prompt):
      let window = try projectWindow()
      try ExtensionConversationBudget.checkText(prompt)
      let budget = conversationBudget(for: loaded.folder)
      try budget.admitTurn()

      window.newConversation(nil)
      guard let conversation = window.current else { throw ToolFailure("The new conversation could not be opened.") }

      conversation.send(prompt)
      budget.recordTurn(in: conversation)
    case .insertIntoPrompt(let text):
      let window = try projectWindow()
      try ExtensionConversationBudget.checkText(text)
      guard let conversation = window.current else { throw ToolFailure("The window shows no conversation.") }
      guard conversation.edit == nil, conversation.rewinding == nil else { throw ToolFailure("The user is editing an earlier prompt in the conversation.") }
      guard conversation.content.prompt.draft.utf8.count + text.utf8.count <= 64 << 10 else {
        throw ToolFailure("The app cannot extend the draft past 64 KB.")
      }

      try conversationBudget(for: loaded.folder).admitInsert()
      conversation.content.prompt.draft += text
    case .open(let url):
      guard let window else { return try openInBrowser(url, for: loaded) }

      if url.isFileURL {
        guard url.standardizedFileURL.path.hasPrefix(window.project.standardizedFileURL.path + "/") else { throw ToolFailure("open(_:) opens only files inside the project.") }

        window.current?.showInViewer(.file(url))
        break
      }

      guard ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw ToolFailure("open(_:) takes a file URL or an http or https address.") }
      guard url.absoluteString.utf8.count <= 2048 else { throw ToolFailure("open(_:) takes addresses of at most 2,048 bytes.") }
      guard try await mayOpen(url, for: loaded, in: window) else { throw ToolFailure("The user did not open \(url.absoluteString).") }

      window.current?.showInViewer(.page(url.absoluteString))
    case .openConversation(let id):
      let window = try projectWindow()
      services.windows.showConversation(try window.extensionSession(id), in: window)
    case .openTab(let id):
      let window = try projectWindow()
      guard let tab = loaded.contents?.tabs.first(where: { $0.id == id }) else { throw ToolFailure("The artifact has no tab with the id \(id).") }

      window.current?.viewer.show(runtime.address(of: loaded.folder, mount: tab.id), title: tab.title.isEmpty ? loaded.name : tab.title)
    case .showList(let id):
      let window = try projectWindow()
      guard loaded.lists.contains(where: { $0.id == id }) else { throw ToolFailure("The artifact has no sidebar list with the id \(id).") }

      window.split.showSidebar(.extensionList(runtime.address(of: loaded.folder, list: id)))
    case .openWindow:
      _ = try projectWindow()
      throw ToolFailure("An artifact shown in Theseus has no windows.")
    case .thumbnail, .trashAttachment:
      guard window == nil else { throw ToolFailure("An artifact shown in Theseus has no attachments.") }

      return try await answerAttachment(request, loaded)
    case .fetch(let call):
      let response = try await fetcher(for: loaded.folder).fetch(call.url, method: call.method, headers: call.headers, body: call.body)

      return try JSONEncoder().encode(TheseusResponse(status: response.status, headers: response.headers, body: response.body))
    case .ask(let prompt):
      return try JSONEncoder().encode(try await asks.ask(prompt, for: loaded.folder))
    case .copy(let text):
      guard text.utf8.count <= RunnerContents.clipboardLimit else { throw ToolFailure("Copied text is larger than 64 KB.") }

      copyToPasteboard(text)
    }

    return Data("null".utf8)
  }

  /// An app's process has no project window and Theseus cannot tell when the person last used it, so a link it opens shows its full
  /// address first, and then opens in the default browser.
  private func openInBrowser(_ url: URL, for loaded: LoadedExtension) throws -> Data {
    guard ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw ToolFailure("An app's open(_:) takes an http or https address.") }
    guard url.absoluteString.utf8.count <= 2048 else { throw ToolFailure("open(_:) takes addresses of at most 2,048 bytes.") }
    guard !loaded.askingToOpenLink else { throw ToolFailure("This app already has a link question open.") }

    loaded.askingToOpenLink = true
    defer { loaded.askingToOpenLink = false }

    let opening = ConsentSheet.ask(String(localized: .artifactLinkQuestion(name: loaded.name)), detail: url.absoluteString, confirm: String(localized: .artifactApprovalOpen))
    guard opening else { throw ToolFailure("The user did not open \(url.absoluteString).") }

    NSWorkspace.shared.open(url)
    return Data("null".utf8)
  }

  /// An app the user vouched for opens links without a question. Any other app's link shows its full address first, since the address
  /// can carry anything the app read.
  private func mayOpen(_ url: URL, for loaded: LoadedExtension, in window: ProjectWindowController) async throws -> Bool {
    guard !runtime.trust.isVouched(loaded.folder) else { return true }
    guard let sheetWindow = window.window else { throw ToolFailure("The artifact's window has closed.") }
    guard !loaded.askingToOpenLink else { throw ToolFailure("This app already has a link question open.") }

    loaded.askingToOpenLink = true
    defer { loaded.askingToOpenLink = false }

    return await ConsentSheet.ask(String(localized: .artifactLinkQuestion(name: loaded.name)), detail: url.absoluteString, confirm: String(localized: .artifactApprovalOpen), in: sheetWindow)
  }

  private func conversationBudget(for folder: URL) -> ExtensionConversationBudget {
    if let budget = conversationBudgets[folder.path] { return budget }

    let budget = ExtensionConversationBudget()
    conversationBudgets[folder.path] = budget
    return budget
  }

  /// The app's fetcher, with the hosts its approved manifest lists.
  private func fetcher(for folder: URL) -> AppFetcher {
    let path = ExtensionRegistry.key(for: folder)
    let hosts = runtime.trust.grants(of: folder).hosts

    if let held = fetchers[path], held.hosts == hosts { return held.fetcher }

    let fetcher = AppFetcher(hosts: hosts)
    fetchers[path] = (hosts, fetcher)
    return fetcher
  }

  /// Drops the fetcher of an app whose library entry was forgotten.
  func forget(_ path: String) { fetchers[path] = nil }

  /// `AttachmentImage`'s thumbnails and `trash(attachment:)`.
  private func answerAttachment(_ request: ContextRequest, _ loaded: LoadedExtension) async throws -> Data {
    let attachments = AppAttachments(folder: loaded.folder)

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
        case .prompt(let blocks, _, _, _):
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
