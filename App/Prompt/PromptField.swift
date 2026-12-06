import AppKit

/// Whether the prompt shows its Send button and permission picker, kept in UserDefaults and changed from the View menu. Stop shows either way.
@MainActor @Observable
final class PromptSettings {
  static let shared = PromptSettings()
  private static let key = "ShowsSendButton"

  var showsSendButton = UserDefaults.standard.bool(forKey: key) {
    didSet { UserDefaults.standard.set(showsSendButton, forKey: Self.key) }
  }

  var hidesPermissionPicker = UserDefaults.standard.bool(forKey: "HidesPermissionPicker") {
    didSet { UserDefaults.standard.set(hidesPermissionPicker, forKey: "HidesPermissionPicker") }
  }
}

/// The prompt, in a glass capsule: a text view that grows from one line to eight, then the Send or Stop button.
final class PromptField: NSView, NSTextViewDelegate {
  let textView = PromptTextView(usingTextLayoutManager: true)
  /// Files and images dropped or pasted into the draft, sent with it.
  let attachmentStrip = PromptAttachmentStrip()
  /// The favorite a draft starts with, in place of its code.
  let prefix = StatusChip()
  /// The conversation's model, effort and permission mode.
  let menus = PickMenus()
  /// Favorites whose code a draft can start with, and their chip titles.
  var prefixes: [Favorite: String] = [:]
  /// The favorite whose code the draft started with. Sending applies it before the text goes out.
  private(set) var prefixFavorite: Favorite? {
    didSet { if prefixFavorite != oldValue { onPrefixChange() } }
  }
  /// Backspace turned the chip back into its code, which stays text until the draft is emptied.
  private var keepsPrefixText = false
  var onSend: () -> Void = {}
  var onStop: () -> Void = {}
  /// The draft changed, with a favorite's chip written back as its code.
  var onDraftChange: (String) -> Void = { _ in }
  /// A favorite's chip appeared or went away.
  var onPrefixChange: () -> Void = {}

  /// A turn is running, so an empty draft offers Stop where Send would be.
  var isBusy = false {
    didSet {
      if isBusy != oldValue { updateTrailing() }
    }
  }

  /// The model, effort and mode menus can show, and do while the draft is empty.
  var showsMenus = false {
    didSet {
      if showsMenus != oldValue { updateTrailing() }
    }
  }

  /// Another process has the session open, so nothing can be typed or sent.
  var isLocked = false {
    didSet {
      guard isLocked != oldValue else { return }

      textView.isEditable = !isLocked
      updateTrailing()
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
      updateTrailing()
    }
  }

  var draft: String {
    get { textView.string }
    set {
      showPrefix(nil)
      keepsPrefixText = false
      replaceText(newValue)
    }
  }

  /// Replaces the draft's text and keeps the favorite chip it carries.
  func replaceText(_ text: String) {
    textView.string = text
    textView.undoManager?.removeAllActions()
    textView.didChangeText()
  }

  private static let font = NSFont.systemFont(ofSize: 14)
  private static let lineHeight = ceil(font.ascender - font.descender + font.leading)
  private static let oneLineHeight = 30.0
  private static let padding = 6.0
  /// The field's height with one line of draft.
  static let restingHeight = oneLineHeight + padding * 2
  private let scrollView = NSScrollView()
  private let button = NSButton()
  /// The menus and Send or Stop, at the end of the text's first line.
  private lazy var trailing = NSStackView(views: [menus, button])
  private lazy var height = heightAnchor.constraint(equalToConstant: Self.restingHeight)
  private lazy var textAtTop = scrollView.topAnchor.constraint(equalTo: scrollView.superview!.topAnchor, constant: Self.padding)
  private lazy var textBelowStrip = scrollView.topAnchor.constraint(equalTo: attachmentStrip.bottomAnchor, constant: Self.stripGap)
  private static let stripGap = 4.0
  /// Room kept between the text and the capsule's right edge, which the trailing controls sit inside.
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
    textView.onDeleteAtStart = { [unowned self] in prefixToText() }
    textView.onAttach = { [unowned self] in if !isLocked { attachments += $0 } }
    attachmentStrip.onRemove = { [unowned self] id in attachments.removeAll { $0.id == id } }
    attachmentStrip.isHidden = true
    textView.setAccessibilityLabel(String(localized: .promptLabel))

    scrollView.documentView = textView
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true

    button.isBordered = false
    button.imagePosition = .imageOnly
    button.target = self
    button.action = #selector(pressButton)

    prefix.fill = .quaternarySystemFill
    prefix.isHidden = true
    prefix.target = self
    prefix.action = #selector(clickPrefix)
    trailing.spacing = 10
    trailing.alignment = .centerY

    // The chip and the trailing controls sit in the text's first line and scroll with it, so later lines run at full width.
    textView.addSubview(prefix)
    textView.addSubview(trailing)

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
      scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Self.padding),
      button.widthAnchor.constraint(equalToConstant: Self.oneLineHeight),
      button.heightAnchor.constraint(equalToConstant: Self.oneLineHeight)
    ])

    // The text rewraps when the field's width changes, which changes the height it needs.
    NotificationCenter.default.addObserver(self, selector: #selector(textFrameChanged), name: NSView.frameDidChangeNotification, object: textView)
    NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.frameDidChangeNotification, object: scrollView.contentView)
    windowActiveChanged()
    keepCurrent(self) { $0.updateTrailing() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptField is built in code") }

  /// A click in the capsule's padding lands in the text.
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(textView)
  }

  func textDidChange(_ notification: Notification) {
    matchPrefix()
    onDraftChange((prefixFavorite.map { $0.code + ": " } ?? "") + textView.string)
    fitHeight()
    updateTrailing()
  }

  /// Only the main window's Send button and line counts have color.
  func windowActiveChanged() { updateTrailing() }

  /// A draft that starts with a known `code: ` loses those characters to the chip.
  private func matchPrefix() {
    let draft = textView.string

    if draft.isEmpty { keepsPrefixText = false }

    guard prefixFavorite == nil, !keepsPrefixText, let match = Favorite.prefix(of: draft, among: Array(prefixes.keys)) else { return }

    textView.textStorage?.replaceCharacters(in: NSRange(draft.startIndex..<draft.index(draft.startIndex, offsetBy: match.length), in: draft), with: "")
    textView.undoManager?.removeAllActions()
    showPrefix(match.favorite)
  }

  /// Puts the chip's code back as text, caret after its colon, so `fe:` can still be sent as written.
  private func prefixToText() -> Bool {
    guard let favorite = prefixFavorite else { return false }

    let code = favorite.code + ":"
    keepsPrefixText = true
    showPrefix(nil)
    textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: code)
    textView.setSelectedRange(NSRange(location: code.utf16.count, length: 0))
    textView.undoManager?.removeAllActions()
    textView.didChangeText()
    return true
  }

  @objc private func clickPrefix() {
    _ = prefixToText()
    window?.makeFirstResponder(textView)
  }

  private func showPrefix(_ favorite: Favorite?) {
    prefixFavorite = favorite
    prefix.isHidden = favorite == nil
    defer { layoutInline() }
    guard let favorite else { return }

    let title = prefixes[favorite] ?? favorite.code
    prefix.text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium), .foregroundColor: NSColor.labelColor])
    prefix.toolTip = title
    prefix.setAccessibilityLabel(String(localized: .favoritesMenu))
    prefix.setAccessibilityValue(title)
  }

  /// Places the chip and the trailing controls in the first line and keeps that line's text clear of them.
  /// Every line also keeps clear of the capsule's right edge, which the trailing controls sit closer to.
  private func layoutInline() {
    guard let container = textView.textContainer else { return }

    let width = textView.bounds.width
    let line = Self.lineHeight - 1
    var rects = [NSRect(x: width - Self.edgeGap, y: 0, width: Self.edgeGap, height: 100_000)]

    if !prefix.isHidden {
      let size = prefix.intrinsicContentSize
      prefix.frame = NSRect(x: textView.textContainerOrigin.x, y: (Self.oneLineHeight - size.height) / 2, width: size.width, height: size.height)
      rects.append(NSRect(x: 0, y: 0, width: size.width + 1, height: line))
    }

    let controls = trailing.fittingSize.width
    trailing.frame = NSRect(x: width - controls, y: 0, width: controls, height: Self.oneLineHeight)

    if controls > 0 { rects.append(NSRect(x: width - controls - 8, y: 0, width: controls + 8, height: line)) }

    guard container.exclusionPaths.map(\.bounds) != rects else { return }

    container.exclusionPaths = rects.map { NSBezierPath(rect: $0) }
  }

  @objc private func textFrameChanged() {
    layoutInline()
    fitHeight()
  }

  private func updateTrailing() {
    let label = String(localized: stops ? .promptStop : .promptSend)
    let symbol = stops ? "stop.circle.fill" : "arrow.up.circle.fill"
    var tint = NSColor.secondaryLabelColor

    if !stops, window?.isMainWindow == true { tint = .controlAccentColor }

    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 22, weight: .regular))
    button.contentTintColor = tint
    button.toolTip = label
    button.setAccessibilityLabel(label)
    button.isEnabled = !isLocked && (stops || !isDraftEmpty)
    button.isHidden = !stops && !PromptSettings.shared.showsSendButton
    menus.isHidden = !showsMenus
    layoutInline()
  }

  @objc private func pressButton() {
    if stops { return onStop() }

    onSend()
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
