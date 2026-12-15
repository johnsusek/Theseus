import AppKit
import TheseusCore
import TheseusUI
import UniformTypeIdentifiers

/// A conversation window's content: the transcript and the prompt field floating over its bottom edge.
/// The history covers it all on the window's own background.
final class ConversationView: NSView {
  let transcript = TranscriptView()
  let prompt = PromptField()
  let historyPage = HistoryPage()
  private let backdrop = NSBox()
  /// How far the prompt field sits above the bottom edge.
  static let promptMargin = 8.0
  private let dropRing = DropRing()
  var showsHistory: Bool {
    get { !historyPage.isHidden }
    set {
      historyPage.isHidden = !newValue
      backdrop.isHidden = !newValue
    }
  }

  init() {
    super.init(frame: .zero)
    prompt.textView.finder = transcript.textView
    prompt.textView.onTabOut = { [unowned self] in transcript.focusQuestion() }
    transcript.onLeaveCard = { [unowned self] in window?.makeFirstResponder(prompt.textView) }
    backdrop.boxType = .custom
    backdrop.borderWidth = 0
    backdrop.fillColor = .windowBackgroundColor
    dropRing.isHidden = true
    showsHistory = false
    registerForDraggedTypes([.fileURL, .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)])

    for view in [transcript, prompt, backdrop, historyPage, dropRing] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      widthAnchor.constraint(greaterThanOrEqualToConstant: 500),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
      transcript.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      transcript.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.promptMargin),
      transcript.leadingAnchor.constraint(equalTo: leadingAnchor),
      transcript.trailingAnchor.constraint(equalTo: trailingAnchor),
      backdrop.topAnchor.constraint(equalTo: topAnchor),
      backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
      backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
      backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
      prompt.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      prompt.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      prompt.bottomAnchor.constraint(equalTo: transcript.bottomAnchor),
      historyPage.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
      historyPage.leadingAnchor.constraint(equalTo: leadingAnchor),
      historyPage.trailingAnchor.constraint(equalTo: trailingAnchor),
      historyPage.bottomAnchor.constraint(equalTo: bottomAnchor),
      dropRing.topAnchor.constraint(equalTo: prompt.topAnchor, constant: -DropRing.outset),
      dropRing.leadingAnchor.constraint(equalTo: prompt.leadingAnchor, constant: -DropRing.outset),
      dropRing.trailingAnchor.constraint(equalTo: prompt.trailingAnchor, constant: DropRing.outset),
      dropRing.bottomAnchor.constraint(equalTo: prompt.bottomAnchor, constant: DropRing.outset)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationView is built in code") }

  private var takesDrops: Bool { !prompt.isHidden && !prompt.isLocked && !showsHistory }

  /// Files and images dropped anywhere in the conversation attach to the draft.
  override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    let accepts = takesDrops && PromptAttachment.canRead(sender.draggingPasteboard)
    dropRing.isHidden = !accepts
    return accepts ? .copy : []
  }

  override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropRing.isHidden = true }

  override func draggingEnded(_ sender: any NSDraggingInfo) { dropRing.isHidden = true }

  override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let attachments = PromptAttachment.read(from: sender.draggingPasteboard, textWins: false)
    guard takesDrops, !attachments.isEmpty else { return false }

    prompt.attachments += attachments
    window?.makeFirstResponder(prompt.textView)
    return true
  }

  /// The transcript's last lines scroll clear of the field, however tall the draft makes it.
  override func layout() {
    super.layout()
    transcript.bottomInset = prompt.isHidden ? 0 : prompt.frame.height + Self.promptMargin
  }
}

/// The system focus ring around the prompt field while a drop would attach to the draft. The view reaches past the field so the ring,
/// which draws outside its shape, is not clipped.
private final class DropRing: NSView {
  static let outset = 4.0

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draw(_ dirtyRect: NSRect) {
    NSFocusRingPlacement.only.set()
    NSBezierPath(roundedRect: bounds.insetBy(dx: Self.outset, dy: Self.outset), xRadius: PromptField.cornerRadius, yRadius: PromptField.cornerRadius).fill()
  }
}
