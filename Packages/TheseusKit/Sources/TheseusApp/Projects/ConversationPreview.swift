import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore

/// Under the Projects window's conversations or search results: the selected one's transcript, read only, following it as it works.
/// Its links, files and pages open in the conversation's own window, which comes forward.
final class ConversationPreview: NSViewController {
  private let services: AppServices
  private let transcript = TranscriptView()
  private let note = NSTextField(labelWithString: "")
  /// The note while no row is selected.
  private let placeholder: String
  private(set) var session: Session?
  /// The turn to scroll to once the transcript holds it.
  private var revealing: Int?
  /// Counts the conversations shown and each time one's observations start over, so only the newest observations and load keep running.
  private var generation = 0
  private var loading: Task<Void, Never>?
  private var isLoaded = false
  private var streamingRefresh: Task<Void, Never>?
  private var renderedRevision: Int?

  init(services: AppServices, placeholder: String = String(localized: .projectsPreviewNone)) {
    self.services = services
    self.placeholder = placeholder
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationPreview is built in code") }

  override func loadView() {
    transcript.canFork = false
    transcript.canEdit = false
    transcript.canStep = false
    transcript.cards.canReply = false
    transcript.cards.onCloseNextStep = { [unowned self] in session?.dismissAsk() }
    transcript.onLink = { [unowned self] link in
      guard let url = link as? URL, url.scheme == turnLinkScheme else { return conversation()?.openLink(link) ?? false }

      if let turn = Int(url.absoluteString.dropFirst(turnLinkScheme.count + 1)) { transcript.showTurn(turn) }

      return true
    }
    transcript.cards.onOpenPage = { [unowned self] address in conversation()?.showInViewer(.page(address)) }
    transcript.onOpenFile = { [unowned self] path in
      guard let conversation = conversation() else { return }

      conversation.showInViewer(.file(FilePaths.resolve(path, in: conversation.folder)))
    }
    transcript.fileOfLink = { [unowned self] link in session.flatMap { ConversationLinks.file(ofLink: link, in: $0.workingDirectory) } }
    let fileActions = FileActions(transcript: transcript)
    fileActions.window = { [unowned self] in view.window }
    transcript.fileItems = fileActions.transcriptItems
    note.font = .preferredFont(forTextStyle: .title3)
    note.textColor = .secondaryLabelColor
    note.alignment = .center
    note.stringValue = placeholder

    let root = NSView()

    for view in [transcript, note] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      transcript.topAnchor.constraint(equalTo: root.topAnchor),
      transcript.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      transcript.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      transcript.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      note.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      note.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      note.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    transcript.isHidden = true
    view = root
  }

  /// Shows the conversation when it is the one row selected, scrolled to `turn` when given; otherwise how many rows are, or that none
  /// is. A group alone shows nothing.
  func show(_ picked: [Session], rows: Int, turn: Int? = nil) {
    loadViewIfNeeded()
    let next = picked.count == 1 && rows == 1 ? picked[0] : nil

    if rows == 0 {
      note.stringValue = placeholder
    } else {
      note.stringValue = rows > 1 ? String(localized: .projectsPreviewSelected(count: rows)) : ""
    }

    note.isHidden = next != nil
    transcript.isHidden = next == nil
    revealing = turn
    guard next !== session else { return revealTurn() }

    leave()
    session = next
    guard let next else { return }

    transcript.resume(nil)
    services.workspace.retainHistory(next)
    follow(next)
  }

  /// Scrolls to the turn asked for once the history is read and the transcript holds it.
  private func revealTurn() {
    guard let turn = revealing, loading == nil, transcript.hasTurn(turn) else { return }

    revealing = nil
    transcript.showTurn(turn)
  }

  /// The conversation in its project's window, which comes forward with it.
  private func conversation() -> ConversationController? {
    guard let session else { return nil }

    services.windows.showConversation(session)
    return services.windows.conversation(for: session)
  }

  /// Lets the history of the conversation shown go, unless its own window shows it too.
  private func leave() {
    generation += 1
    loading?.cancel()
    loading = nil
    isLoaded = false
    streamingRefresh?.cancel()
    streamingRefresh = nil
    renderedRevision = nil
    transcript.isLoading = false
    _ = transcript.takePlace()
    guard let session, services.windows.conversation(for: session)?.isShown != true else { return }

    services.workspace.deferHistoryRelease(session)
  }

  /// Shows the transcript as it changes, and its streamed text between changes. A history released under it, as its own window
  /// hides it, is read again.
  private func follow(_ session: Session) {
    generation += 1

    keepCurrent(self) { [generation] preview in
      guard preview.generation == generation else { return }

      let live = session.live
      let isRunning = live?.isRunning == true

      // Read once when shown, and again when released under it: a first prompt with no turns is a history let go.
      let isReleased = preview.isLoaded && session.transcript.turns.isEmpty && session.firstPrompt != nil

      if !isRunning, preview.loading == nil, !preview.isLoaded || isReleased { return preview.load(session) }

      guard preview.loading == nil else { return }

      let tasks = live?.taskList.tasks ?? TaskList(session.transcript).tasks
      let input = TranscriptInput(transcript: session.transcript, streaming: live?.streamingSnapshot.blocks ?? [], tasks: tasks, isLive: isRunning || session.owner != nil || session.isAgentRunning, folder: session.workingDirectory, attachedPaths: preview.services.sessionStores.attachedPaths.byPrompt)
      preview.transcript.show(input, requests: [], projectName: session.project?.name ?? session.workingDirectory.lastPathComponent)
      preview.renderedRevision = session.transcriptRevision
      preview.revealTurn()
    }

    keepCurrent(self) { [generation] preview in
      guard preview.generation == generation else { return }

      _ = session.live?.streaming
      preview.scheduleStreamingRefresh(session)
    }
  }

  private func load(_ session: Session) {
    transcript.isLoading = true
    loading = Task { [weak self, generation, workspace = services.workspace] in
      var failure: (any Error)?

      do {
        try await workspace.loadHistory(session)
      } catch {
        failure = error
      }

      guard let self, !Task.isCancelled, self.generation == generation else { return }

      transcript.isLoading = false
      loading = nil
      isLoaded = true

      // Shown in place of the transcript, and not tried again until the conversation is picked again.
      if let failure {
        log.error("Could not load the preview's history: \(failure.localizedDescription, privacy: .public)")
        self.generation += 1
        note.stringValue = String(localized: .Shared.conversationLoadFailed)
        note.isHidden = false
        transcript.isHidden = true
        return
      }

      // The load may change nothing observed, such as a transcript that stays empty, so the observations start over here.
      follow(session)
    }
  }

  private func scheduleStreamingRefresh(_ session: Session) {
    guard streamingRefresh == nil else { return }

    streamingRefresh = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(33))
      } catch {
        return
      }

      guard let self, !Task.isCancelled else { return }

      streamingRefresh = nil
      guard self.session === session, loading == nil, session.transcriptRevision == renderedRevision else { return }

      transcript.showStreaming(session.live?.streamingSnapshot.blocks ?? [])
    }
  }
}
