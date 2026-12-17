import AppKit
import TheseusCore

/// What the conversation on screen has done, as a second transcript that lists only its edits, commands, images and the files it
/// showed, sent or linked. Its rows open files and pages as the conversation's own do.
final class ActivityPanel: NSViewController {
  let transcript = TranscriptView()
  /// The conversation listed, which the transcript's clicks go to.
  private(set) weak var conversation: ConversationController?
  private let empty = NSTextField(labelWithString: String(localized: .activityEmpty))
  /// Whether the list sat at its end as the split view took it out to rearrange, which loses the place.
  private var wasPinned = true

  override func loadView() {
    transcript.scope = .activity
    transcript.canFork = false
    transcript.canReply = false
    transcript.textView.setAccessibilityLabel(String(localized: .toolbarActivity))
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center

    let root = NSView()

    for view in [transcript, empty] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      transcript.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
      transcript.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      transcript.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      transcript.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = root
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    wasPinned = transcript.isPinned
  }

  override func viewDidAppear() {
    super.viewDidAppear()

    if wasPinned { transcript.followBottom() }
  }

  /// Lists what `conversation` did. Another conversation than the last starts with its rows closed as they open by default, at its end.
  /// A list that was empty also moves to its end.
  func show(_ input: TranscriptInput, projectName: String, from conversation: ConversationController) {
    loadViewIfNeeded()

    let isNew = conversation !== self.conversation
    let wasEmpty = transcript.isEmpty

    if isNew {
      self.conversation = conversation
      transcript.reset()
      conversation.wire(transcript)
    }

    transcript.show(TranscriptInput(transcript: input.transcript, folder: input.folder, attachedPaths: input.attachedPaths), requests: [], projectName: projectName)
    empty.isHidden = !transcript.isEmpty

    // The panel may have just opened, so its text is laid out at its new size before the end is found. A conversation's history
    // arrives after it is shown empty, and its rows then need the same.
    if isNew || wasEmpty && !transcript.isEmpty {
      view.layoutSubtreeIfNeeded()
      transcript.followBottom()
    }
  }

  /// Releases the document while the panel is closed.
  func suspend() {
    transcript.suspend()
    conversation = nil
  }

  /// Picks up files deleted since the rows were built.
  func rebuild() {
    guard conversation != nil else { return }

    transcript.rebuild()
    empty.isHidden = !transcript.isEmpty
  }
}
