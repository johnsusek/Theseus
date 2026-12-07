import AppKit

/// The prompt, in a glass capsule: a text view that grows from one line to eight, then the ring that opens the conversation's
/// settings and stops a running turn.
final class PromptField: NSView, NSTextViewDelegate {
  let textView = PromptTextView(usingTextLayoutManager: true)
  /// Files and images dropped or pasted into the draft, sent with it.
  let attachmentStrip = PromptAttachmentStrip()
  /// The conversation's model and effort, at the end of the text's first line. A click opens the conversation's settings.
  /// While a turn runs and the draft is empty it is Stop instead.
  let ring = NSButton()
  var onSend: () -> Void = {}
  var onStop: () -> Void = {}
  /// A click on the ring while it is not Stop.
  var onSettings: () -> Void = {}
  var onDraftChange: (String) -> Void = { _ in }

  /// What the ring draws. Nil hides it: another app has the session open, or no model is known for it.
  var picks: RingPicks? {
    didSet {
      guard picks != oldValue else { return }

      ringImage = picks?.image
      updateRing()
    }
  }

  /// The session runs every tool without asking, which the ring says in a word beside it.
  var showsBypass = false {
    didSet {
      if showsBypass != oldValue { updateRing() }
    }
  }

  /// The model, effort and modes in full, for the ring's tooltip and VoiceOver.
  var summary = "" {
    didSet {
      if summary != oldValue { updateRing() }
    }
  }

  /// A turn is running, so an empty draft turns the ring into Stop.
  var isBusy = false {
    didSet {
      if isBusy != oldValue { updateRing() }
    }
  }

  /// Another process has the session open, so nothing can be typed or sent.
  var isLocked = false {
    didSet {
      guard isLocked != oldValue else { return }

      textView.isEditable = !isLocked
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
      updateRing()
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

  private static let font = NSFont.systemFont(ofSize: 14)
  private static let lineHeight = ceil(font.ascender - font.descender + font.leading)
  private static let oneLineHeight = 30.0
  private static let padding = 6.0
  /// The field's height with one line of draft.
  static let restingHeight = oneLineHeight + padding * 2
  private let scrollView = NSScrollView()
  private var ringImage: NSImage?
  private lazy var height = heightAnchor.constraint(equalToConstant: Self.restingHeight)
  private lazy var textAtTop = scrollView.topAnchor.constraint(equalTo: scrollView.superview!.topAnchor, constant: Self.padding)
  private lazy var textBelowStrip = scrollView.topAnchor.constraint(equalTo: attachmentStrip.bottomAnchor, constant: Self.stripGap)
  private static let stripGap = 4.0
  /// Room kept between the text and the capsule's right edge, which the ring sits inside.
  private static let edgeGap = 8.0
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

    ring.isBordered = false
    ring.imageHugsTitle = true
    ring.contentTintColor = .secondaryLabelColor
    ring.target = self
    ring.action = #selector(pressRing)

    // The ring sits in the text's first line and scrolls with it, so later lines run at full width.
    textView.addSubview(ring)

    glass.cornerRadius = 21
    glass.contentView = content
    glass.translatesAutoresizingMaskIntoConstraints = false
    addSubview(glass)

    for view in [attachmentStrip, scrollView] {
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
      scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.padding),
      scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
      scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Self.padding)
    ])

    // The text rewraps when the field's width changes, which changes the height it needs.
    NotificationCenter.default.addObserver(self, selector: #selector(textFrameChanged), name: NSView.frameDidChangeNotification, object: textView)
    NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
    updateRing()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptField is built in code") }

  /// A click in the capsule's padding lands in the text.
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(textView)
  }

  func textDidChange(_ notification: Notification) {
    onDraftChange(textView.string)
    fitHeight()
    updateRing()
  }

  /// Only the main window's Bypass has color.
  func windowActiveChanged() { updateRing() }

  /// Places the ring in the first line and keeps that line's text clear of it.
  /// Every line also keeps clear of the capsule's right edge, which the ring sits closer to.
  private func layoutInline() {
    guard let container = textView.textContainer else { return }

    let width = textView.bounds.width
    var rects = [NSRect(x: width - Self.edgeGap, y: 0, width: Self.edgeGap, height: 100_000)]

    if !ring.isHidden {
      // Alone, the ring is centered in a square the height of the line, which centers it in the capsule's round end.
      let titled = ring.imagePosition == .imageOnly ? 0 : ceil(ring.intrinsicContentSize.width) + 8
      let controls = max(titled, Self.oneLineHeight)
      ring.frame = NSRect(x: width - controls, y: 0, width: controls, height: Self.oneLineHeight)
      rects.append(NSRect(x: width - controls - 8, y: 0, width: controls + 8, height: Self.lineHeight - 1))
    }

    guard container.exclusionPaths.map(\.bounds) != rects else { return }

    container.exclusionPaths = rects.map { NSBezierPath(rect: $0) }
  }

  @objc private func textFrameChanged() {
    layoutInline()
    fitHeight()
  }

  private func updateRing() {
    defer { layoutInline() }
    ring.isHidden = !stops && picks == nil
    ring.imagePosition = .imageOnly
    ring.title = ""
    ring.setAccessibilityValue(nil)

    if stops {
      let label = String(localized: .promptStop)
      // The symbol's circle at this size is the ring's, so the two swap in place.
      ring.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: label)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: RingPicks.diameter, weight: .regular))
      ring.toolTip = label
      ring.setAccessibilityLabel(label)
      return
    }

    guard picks != nil else { return }

    ring.image = ringImage
    ring.toolTip = summary
    ring.setAccessibilityLabel(String(localized: .conversationSettingsTitle))
    ring.setAccessibilityValue(summary)
    guard showsBypass else { return }

    let color = window?.isMainWindow == true ? NSColor.systemRed : .secondaryLabelColor
    ring.imagePosition = .imageLeading
    ring.attributedTitle = NSAttributedString(string: String(localized: .modeBypass), attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium), .foregroundColor: color])
  }

  @objc private func pressRing() {
    if stops { return onStop() }

    onSettings()
  }

  @objc private func fitHeight() {
    guard let layout = textView.textLayoutManager else { return assertionFailure("The prompt fell back to TextKit 1") }

    layout.ensureLayout(for: layout.documentRange)
    let inset = textView.textContainerInset.height * 2
    let text = min(max(layout.usageBoundsForTextContainer.height + inset, Self.oneLineHeight), Self.lineHeight * 8 + inset)
    let strip = attachments.isEmpty ? 0 : 6 + PromptAttachmentStrip.tileSize + Self.stripGap
    let wanted = ceil(text) + Self.padding * 2 + strip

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
