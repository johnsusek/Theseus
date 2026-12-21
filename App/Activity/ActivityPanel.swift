import AppKit
import TheseusCore

/// What the conversation on screen has done, as a second transcript that lists only its edits, images and the files it
/// showed, sent or linked. Its rows open files and pages as the conversation's own do.
final class ActivityPanel: NSViewController {
  let transcript = TranscriptView(builder: { TranscriptBuilder(activity: ActivityBuilder()) }, style: .activity)
  /// The conversation listed, which the transcript's clicks go to.
  private(set) weak var conversation: ConversationController?
  private let empty = NSTextField(labelWithString: String(localized: .activityEmpty))

  override func loadView() {
    transcript.canFork = false
    transcript.cards.canReply = false
    transcript.textView.setAccessibilityLabel(String(localized: .toolbarActivity))
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    // Pinned edge to edge, the label's hugging would tie the split items' holding priority and pull the panel back after a drag.
    empty.setContentHuggingPriority(.init(1), for: .horizontal)

    // Opaque, since it covers the Viewer, which stays visible under it so pages Claude drives keep drawing.
    let box = NSBox()
    box.boxType = .custom
    box.borderWidth = 0
    box.contentViewMargins = .zero
    box.fillColor = .windowBackgroundColor
    let root = NSView()
    box.contentView = root

    for view in [transcript, empty] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      transcript.topAnchor.constraint(equalTo: root.topAnchor),
      transcript.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      transcript.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      transcript.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = box
  }

  /// Turns to `conversation`, with no rows until `show` lists them. The conversation listed until now keeps its open rows and the
  /// reader's place for its return; one that was never listed starts with its rows as they open by default, at its end.
  func list(_ conversation: ConversationController) {
    guard conversation !== self.conversation else { return }

    loadViewIfNeeded()
    let place = transcript.takePlace()
    self.conversation?.activityPlace = place
    self.conversation = conversation
    transcript.resume(conversation.activityPlace)
    conversation.wire(transcript)
    empty.isHidden = true
  }

  /// Lists what the conversation did.
  func show(_ input: TranscriptInput, projectName: String) {
    // The panel may have just opened, so it takes its new size before the text is laid out and the reader's place found in it.
    view.layoutSubtreeIfNeeded()
    transcript.show(input, requests: [], projectName: projectName)
    empty.isHidden = !transcript.isEmpty
  }

  /// Releases the document while the panel is closed. Its conversation keeps the place, which the panel finds again as it opens.
  func suspend() {
    conversation?.activityPlace = transcript.takePlace()
    conversation = nil
  }

  /// Picks up files deleted since the rows were built.
  func rebuild() {
    guard conversation != nil else { return }

    transcript.rebuild()
    empty.isHidden = !transcript.isEmpty
  }
}
