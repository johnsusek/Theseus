import AppKit
import AppletHost
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI
import UniformTypeIdentifiers

/// One applet's Claude panel: the conversation on screen, the others the panel showed, which keep running until the applet quits, and
/// a history page of the applet's own conversations. It has no Viewer, terminal or bottom panel, so pages open in the default browser
/// and files in their default apps.
@MainActor
final class AppletPanelController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, ConversationHost, PlanUsageActions {
  let project: URL
  private unowned let agent: AppletAgent
  private(set) var conversations: [ConversationController] = []
  private(set) var current: ConversationController?
  private let planPopover = ControlPopover()
  private let savedFrame: SavedFrame
  /// Esc or the close button hid the panel.
  var onHide: () -> Void = {}

  var workspace: Workspace { agent.workspace }
  var drafts: Drafts { agent.stores.drafts }
  var attachedPaths: AttachedPaths { agent.stores.attachedPaths }
  var modelServers: ModelServerCatalog { agent.modelServers }
  var planMeter: PlanMeter { PlanMeter(agent.usage.planUsage, plan: agent.usage.planName, balance: agent.usage.creditBalance, model: current?.session?.live?.applied.model) }
  var historySessions: [Session] { workspace.projects.first { $0.path.standardizedFileURL == project }?.sessions ?? [] }
  private var id: String { AppletBundle.id(of: project) }

  init(agent: AppletAgent, folder: URL) {
    self.agent = agent
    project = folder.standardizedFileURL
    let panel = AppletPanel()
    savedFrame = SavedFrame(panel, name: "Applet Panel \(AppletBundle.id(of: folder.standardizedFileURL))")
    super.init(window: panel)

    panel.isReleasedWhenClosed = false
    panel.delegate = self
    panel.title = AppletBundles.name(of: project)
    panel.contentView = NSView()
    panel.onHide = { [unowned self] in onHide() }
    // Esc in the prompt or the transcript, not in a card or a find bar, and not while the prompt is composing text.
    panel.hidesOnEscape = { [unowned self] in
      guard let current, let responder = window?.firstResponder else { return false }

      return [current.content.prompt.textView, current.content.transcript.textView].contains { $0 === responder && !$0.hasMarkedText() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("AppletPanelController is built in code") }

  /// Puts `conversation` on screen in place of the one there, which keeps running.
  func show(_ conversation: ConversationController) {
    guard conversation !== current, let content = window?.contentView else { return }

    let previous = current

    if let previous, !previous.content.transcript.isLoading { previous.content.takePicture() }

    previous?.setShown(false)
    previous?.content.removeFromSuperview()
    conversation.host = self
    current = conversation

    if !conversations.contains(where: { $0 === conversation }) { conversations.append(conversation) }

    conversation.content.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(conversation.content)
    NSLayoutConstraint.activate([
      conversation.content.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      conversation.content.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      conversation.content.topAnchor.constraint(equalTo: content.topAnchor),
      conversation.content.bottomAnchor.constraint(equalTo: content.bottomAnchor)
    ])
    conversation.setShown(true)
    window?.makeFirstResponder(conversation.focusView)
  }

  /// The conversation of `session` here, made when the panel has none.
  func conversation(for session: Session) -> ConversationController {
    conversations.first { $0.session === session } ?? ConversationController(host: self, session: session)
  }

  /// Puts the panel on screen, at its saved frame, or the first time beside `appletWindow`, the applet's key window, or in the middle of
  /// the screen when the applet shows none. The panel takes the keyboard while the applet stays the active app.
  func open(beside appletWindow: NSRect) {
    guard let window else { return }

    if !window.isVisible, !savedFrame.restore(), let visible = (NSScreen.screens.first { $0.frame.intersects(appletWindow) } ?? NSScreen.main)?.visibleFrame {
      var frame = window.frame

      if appletWindow.isEmpty {
        frame.origin = NSPoint(x: visible.midX - frame.width / 2, y: visible.minY + (visible.height - frame.height) * 2 / 3)
      } else {
        let right = appletWindow.maxX + 12
        frame.origin.x = right + frame.width <= visible.maxX ? right : max(visible.minX, appletWindow.minX - 12 - frame.width)
        frame.origin.y = max(visible.minY, appletWindow.maxY - frame.height)
      }

      window.setFrame(frame, display: false)
    }

    window.orderFrontRegardless()
    window.makeKey()
  }

  /// The applet quit, so its conversations close with the panel.
  func closeAll() {
    for conversation in conversations { conversation.close() }

    conversations = []
    current = nil
    window?.orderOut(nil)
  }

  // MARK: Commands

  /// Conversation > New Conversation: the panel's blank conversation, made when it has none.
  @objc func newConversation(_ sender: Any?) {
    show(conversations.first(where: \.isBlank) ?? ConversationController(host: self, session: nil))
  }

  /// The prompt's plan usage popover. Opening it reads the limits again.
  @objc func showPlanUsage(_ sender: Any?) {
    guard let gauge = sender as? NSView else { return }

    let list = MeterListController()
    list.action = MeterListAction(title: String(localized: .planUsageSeeAll), symbol: "arrow.right") { NSWorkspace.shared.open(URL(string: "https://claude.ai/settings/usage")!) }
    planPopover.open(list) { popover in
      keepCurrent(list) { [weak self] list in
        guard let self else { return }

        let meter = planMeter
        list.header = meter.header
        list.rows = meter.rows(burn: meter.creditsBurn())
        list.note = workspace.promptSuggestions && meter.isNearLimit ? String(localized: .planUsageSuggestionsPaused) : nil
      }

      popover.show(relativeTo: gauge.bounds, of: gauge, preferredEdge: gauge.isFlipped ? .maxY : .minY)
      Task { await current?.session?.live?.readPlanUsage() }
    }
  }

  /// Menu commands and buttons with no target reach the conversation on screen, whichever view has focus.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    if let target = current?.target(forAction: action) { return target }

    return super.supplementalTarget(forAction: action, sender: sender)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { true }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    onHide()
    return false
  }

  // MARK: ConversationHost

  func transcriptLevel(in folder: URL) -> TranscriptLevel { .normal }

  /// A conversation of this applet shows here; one of another applet shows in that applet's panel.
  func showConversation(_ session: Session, here: Bool) {
    guard here || session.project?.path.standardizedFileURL != project else { return show(conversation(for: session)) }

    agent.panels.show(session)
  }

  /// A page opens in the default browser and a file in its default app, or in the Finder when opening it would run it.
  func open(_ target: ViewerTarget, for conversation: ConversationController) {
    switch target {
    case .page(let address):
      guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()) else { return open(.file(FilePaths.resolve(address, in: conversation.folder)), for: conversation) }

      NSWorkspace.shared.open(url)
    case .file(let url, _):
      guard FileManager.default.fileExists(atPath: url.path) else { return NSSound.beep() }
      guard Self.opensInDefaultApp(url) else { return NSWorkspace.shared.activateFileViewerSelecting([url]) }

      NSWorkspace.shared.open(url)
    }
  }

  /// Whether a file opens in its default app from a link: documents, pictures, media and PDFs, but no folder, package, script or program,
  /// which a link Claude wrote must not start.
  nonisolated static func opensInDefaultApp(_ url: URL) -> Bool {
    do {
      let values = try url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey])
      guard values.isDirectory != true, let type = values.contentType else { return false }

      let runs: [UTType] = [.executable, .script, .shellScript, .application, .applicationBundle, .package]
      let shows: [UTType] = [.text, .image, .audiovisualContent, .pdf]

      return !runs.contains { type.conforms(to: $0) } && shows.contains { type.conforms(to: $0) }
    } catch {
      log.error("Type of \(url.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  /// Claude starts only in an applet in the Dock.
  func confirmTrust(_ folder: URL) async throws {
    guard AppletBundle.isDocked(folder) else { throw ToolFailure("The agent runs Claude only in applets in the Dock, and \(folder.path) is not one.") }
  }

  func markRead(_ session: Session) throws { try workspace.markRead(session) }

  /// The applet's session reads only its folder, so files attached to the prompt are copied into it.
  var importAttachment: ((_ url: URL, _ folder: URL) async throws -> ControlAttachment)? {
    { [agent, id] url, _ in try await agent.host.importAttachment(id, at: url.path) }
  }

  /// Puts the applet's files back as they were before the rewound turn.
  var restoreFolder: ((_ prompts: [String]) async throws -> Void)? {
    { [agent, id] prompts in try await agent.host.restore(id, before: prompts) }
  }

  /// In an applet with no Swift files yet, the question that starts it.
  var blankPlaceholder: String? { AppletSources.files(in: project).isEmpty ? String(localized: .appletPanelPlaceholder) : nil }

  /// A profile that fixes the mode leaves the conversation nothing to pick.
  var picksMode: Bool { agent.profile(of: project).permissionMode == nil }
}
