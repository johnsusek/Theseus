import AppKit

/// The prompt, in a glass container: a text view that grows from one line to eight, over the row of the conversation's picks and
/// its Send or Stop button.
final class PromptField: NSView, NSTextViewDelegate {
  let textView = PromptTextView(usingTextLayoutManager: true)
  /// Files and images dropped or pasted into the draft, sent with it.
  let attachmentStrip = PromptAttachmentStrip()
  let bar = PromptBar()
  var onSend: () -> Void = {}
  var onStop: () -> Void = {}
  var onDraftChange: (String) -> Void = { _ in }

  /// A turn is running, so an empty draft turns Send into Stop.
  var isBusy = false {
    didSet { if isBusy != oldValue { updateSend() } }
  }

  /// Another process has the session open, so nothing can be typed, attached or sent.
  var isLocked = false {
    didSet {
      guard isLocked != oldValue else { return }

      textView.isEditable = !isLocked
      bar.attach.isEnabled = !isLocked
      updateSend()
    }
  }

  var attachments: [PromptAttachment] {
    get { attachmentStrip.attachments }
    set {
      attachmentStrip.attachments = newValue
      attachmentStrip.isHidden = newValue.isEmpty
      textBelowStrip.isActive = !newValue.isEmpty
      textAtTop.isActive = newValue.isEmpty
      fitHeight()
      updateSend()
    }
  }

  var draft: String {
    get { textView.string }
    set {
      textView.string = newValue
      textView.undoManager?.removeAllActions()
      textView.didChangeText()
    }
  }

  /// Drops the draft's first `length` characters, which rise a little and fade where they stood.
  func consumePrefix(_ length: Int) {
    let text = draft
    let units = text.prefix(length).utf16.count
    let screenRect = textView.firstRect(forCharacterRange: NSRange(location: 0, length: units), actualRange: nil)

    if let window, !screenRect.isEmpty {
      let rect = textView.convert(window.convertFromScreen(screenRect), from: nil).integral

      if let snapshot = textView.bitmapImageRepForCachingDisplay(in: rect) {
        textView.cacheDisplay(in: rect, to: snapshot)
        let image = NSImage(size: rect.size)
        image.addRepresentation(snapshot)
        let ghost = NSImageView(frame: rect)
        ghost.image = image
        textView.addSubview(ghost)
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.3
          context.timingFunction = CAMediaTimingFunction(name: .easeOut)
          ghost.animator().alphaValue = 0
          ghost.animator().setFrameOrigin(NSPoint(x: rect.minX, y: rect.minY - 4))
        } completionHandler: {
          ghost.removeFromSuperview()
        }
      }
    }

    draft = String(text.dropFirst(length))
  }

  private static let font = NSFont.systemFont(ofSize: 14)
  private static let lineHeight = ceil(font.ascender - font.descender + font.leading)
  private static let oneLineHeight = 30.0
  private static let padding = 6.0
  /// The field's height with one line of draft.
  static let restingHeight = oneLineHeight + padding * 2 + PromptBar.height
  private let scrollView = NSScrollView()
  private lazy var height = heightAnchor.constraint(equalToConstant: Self.restingHeight)
  private lazy var textAtTop = scrollView.topAnchor.constraint(equalTo: scrollView.superview!.topAnchor, constant: Self.padding)
  private lazy var textBelowStrip = scrollView.topAnchor.constraint(equalTo: attachmentStrip.bottomAnchor, constant: Self.stripGap)
  private static let stripGap = 4.0
  private var isDraftEmpty: Bool { textView.string.allSatisfy(\.isWhitespace) && attachments.isEmpty }
  private var stops: Bool { isBusy && isDraftEmpty }

  init() {
    super.init(frame: .zero)
    let glass = NSGlassEffectView()
    let content = NSView()

    textView.delegate = self
    textView.font = Self.font
    textView.isRichText = false
    textView.allowsUndo = true
    textView.writingToolsBehavior = .none
    textView.drawsBackground = false
    textView.textContainerInset = NSSize(width: 0, height: (Self.oneLineHeight - Self.lineHeight) / 2)
    textView.isContinuousSpellCheckingEnabled = true
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isAutomaticTextReplacementEnabled = NSSpellChecker.isAutomaticTextReplacementEnabled
    textView.isAutomaticQuoteSubstitutionEnabled = NSSpellChecker.isAutomaticQuoteSubstitutionEnabled
    textView.isAutomaticDashSubstitutionEnabled = NSSpellChecker.isAutomaticDashSubstitutionEnabled
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.widthTracksTextView = true
    textView.onSubmit = { [unowned self] in if !isLocked { onSend() } }
    textView.onAttach = { [unowned self] in if !isLocked { attachments += $0 } }
    attachmentStrip.onRemove = { [unowned self] id in attachments.removeAll { $0.id == id } }
    attachmentStrip.isHidden = true
    textView.setAccessibilityLabel(String(localized: .promptLabel))

    scrollView.documentView = textView
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true

    bar.attach.target = self
    bar.attach.action = #selector(chooseAttachments)
    bar.send.target = self
    bar.send.action = #selector(pressSend)

    glass.cornerRadius = 20
    glass.contentView = content
    glass.translatesAutoresizingMaskIntoConstraints = false
    addSubview(glass)

    for view in [attachmentStrip, scrollView, bar] {
      view.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(view)
    }

    NSLayoutConstraint.activate([
      height,
      glass.topAnchor.constraint(equalTo: topAnchor),
      glass.bottomAnchor.constraint(equalTo: bottomAnchor),
      glass.leadingAnchor.constraint(equalTo: leadingAnchor),
      glass.trailingAnchor.constraint(equalTo: trailingAnchor),
      textAtTop,
      attachmentStrip.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.padding + 6),
      attachmentStrip.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
      attachmentStrip.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
      attachmentStrip.heightAnchor.constraint(equalToConstant: PromptAttachmentStrip.tileSize),
      scrollView.bottomAnchor.constraint(equalTo: bar.topAnchor),
      scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
      scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
      bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.padding)
    ])

    // The text rewraps when the field's width changes, which changes the height it needs.
    NotificationCenter.default.addObserver(self, selector: #selector(fitHeight), name: NSView.frameDidChangeNotification, object: textView)
    NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
    updateSend()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptField is built in code") }

  /// A click in the container's padding or the row's empty space lands in the text.
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(textView)
  }

  func textDidChange(_ notification: Notification) {
    onDraftChange(textView.string)
    fitHeight()
    updateSend()
  }

  func windowActiveChanged() { bar.windowActiveChanged() }

  private func updateSend() { bar.showSend(stops: stops, canSend: !isLocked && !isDraftEmpty) }

  @objc private func pressSend() {
    if stops { return onStop() }

    if !isLocked { onSend() }
  }

  /// Files and folders picked in a sheet join the draft's attachments.
  @objc private func chooseAttachments() {
    guard let window, !isLocked else { return }

    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = true

    Task {
      guard await panel.beginSheetModal(for: window) == .OK else { return }

      attachments += panel.urls.map(PromptAttachment.init(url:))
    }
  }

  @objc private func fitHeight() {
    guard let layout = textView.textLayoutManager else { return assertionFailure("The prompt fell back to TextKit 1") }

    layout.ensureLayout(for: layout.documentRange)
    let inset = textView.textContainerInset.height * 2
    let text = min(max(layout.usageBoundsForTextContainer.height + inset, Self.oneLineHeight), Self.lineHeight * 8 + inset)
    let strip = attachments.isEmpty ? 0 : 6 + PromptAttachmentStrip.tileSize + Self.stripGap
    let wanted = ceil(text) + Self.padding * 2 + PromptBar.height + strip

    if height.constant != wanted { height.constant = wanted }
  }

  /// The text view grows before the field does and scrolls the caret into view, which leaves the clip scrolled once the field catches up.
  /// While the draft fits, the clip stays at the top. The text view's frame can stay taller than its text after the field shrinks, so
  /// the text's own height decides.
  @objc private func clipChanged() {
    let clip = scrollView.contentView
    guard clip.bounds.minY != 0, let layout = textView.textLayoutManager else { return }

    layout.ensureLayout(for: layout.documentRange)
    guard layout.usageBoundsForTextContainer.height + textView.textContainerInset.height * 2 <= clip.bounds.height + 0.5 else { return }

    clip.scroll(to: .zero)
    scrollView.reflectScrolledClipView(clip)
  }
}
