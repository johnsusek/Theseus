import AppKit
import ClaudeWorkspace
import TheseusCore

/// Under the Projects window's conversations: the selected one's transcript, read only, following it as it works. Its links, files and
/// pages open in the conversation's own window, which comes forward.
final class ConversationPreview: NSViewController {
  unowned let app: AppDelegate
  private let transcript = TranscriptView()
  private let note = NSTextField(labelWithString: "")
  private(set) var session: Session?
  /// Counts the conversations shown and each time one's observations start over, so only the newest observations and load keep running.
  private var generation = 0
  private var loading: Task<Void, Never>?
  private var isLoaded = false
  private var streamingRefresh: Task<Void, Never>?
  private var renderedRevision: Int?

  init(app: AppDelegate) {
    self.app = app
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationPreview is built in code") }

  override func loadView() {
    transcript.canFork = false
    transcript.canEdit = false
    transcript.canStep = false
    transcript.canReply = false
    transcript.onCloseNextStep = { [unowned self] in session?.dismissAsk() }
    transcript.onLink = { [unowned self] link in
      guard let url = link as? URL, url.scheme == turnLinkScheme else { return conversation()?.openLink(link) ?? false }

      if let turn = Int(url.absoluteString.dropFirst(turnLinkScheme.count + 1)) { transcript.showTurn(turn) }

      return true
    }
    transcript.onOpenPage = { [unowned self] address in conversation()?.showInViewer(.page(address)) }
    transcript.onOpenFile = { [unowned self] path in
      guard let conversation = conversation() else { return }

      conversation.showInViewer(.file(FilePaths.resolve(path, in: conversation.folder)))
    }
    transcript.fileOfLink = { [unowned self] link in session.flatMap { ConversationController.file(ofLink: link, in: $0.workingDirectory) } }
    transcript.fileActions.window = { [unowned self] in view.window }
    note.font = .preferredFont(forTextStyle: .title3)
    note.textColor = .secondaryLabelColor
    note.alignment = .center
    note.stringValue = String(localized: .projectsPreviewNone)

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

  /// Shows the conversation when it is the one row selected; otherwise how many rows are, or that none is. A group alone shows nothing.
  func show(_ picked: [Session], rows: Int) {
    loadViewIfNeeded()
    let next = picked.count == 1 && rows == 1 ? picked[0] : nil

    if rows == 0 {
      note.stringValue = String(localized: .projectsPreviewNone)
    } else {
      note.stringValue = rows > 1 ? String(localized: .projectsPreviewSelected(count: rows)) : ""
    }

    note.isHidden = next != nil
    transcript.isHidden = next == nil
    guard next !== session else { return }

    leave()
    session = next
    guard let next else { return }

    transcript.resume(nil)
    app.workspace.retainHistory(next)
    follow(next)
  }

  /// The conversation in its project's window, which comes forward with it.
  private func conversation() -> ConversationController? {
    guard let session else { return nil }

    app.showConversation(session)
    return app.conversation(for: session)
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
    guard let session, app.conversation(for: session)?.isShown != true else { return }

    app.workspace.deferHistoryRelease(session)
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
      let input = TranscriptInput(transcript: session.transcript, streaming: live?.streamingSnapshot.blocks ?? [], tasks: tasks, isLive: isRunning || session.owner != nil || session.isAgentRunning, folder: session.workingDirectory, attachedPaths: preview.app.attachedPaths.all)
      preview.transcript.show(input, requests: [], projectName: session.project?.name ?? session.workingDirectory.lastPathComponent)
      preview.renderedRevision = session.transcriptRevision
    }

    keepCurrent(self) { [generation] preview in
      guard preview.generation == generation else { return }

      _ = session.live?.streaming
      preview.scheduleStreamingRefresh(session)
    }
  }

  private func load(_ session: Session) {
    transcript.isLoading = true
    loading = Task { [weak self, generation, workspace = app.workspace] in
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
        log.error("Could not load the preview's history: \(failure.localizedDescription)")
        self.generation += 1
        note.stringValue = String(localized: .conversationLoadFailed)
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
