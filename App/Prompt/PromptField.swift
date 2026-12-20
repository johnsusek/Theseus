import AppKit
import TheseusCore
import TheseusUI

/// The prompt, in a glass container: a Markdown editor that grows from one line to eight, over the row of the conversation's picks and
/// its Send or Stop button. Return sends; Shift-Return and Option-Return insert a newline.
final class PromptField: NSView {
  let editor = PromptEditor()
  /// Files and images dropped or pasted into the draft, sent with it.
  let attachmentStrip = PromptAttachmentStrip()
  let bar = PromptBar()
  var onSend: () -> Void = {}
  var onStop: () -> Void = {}
  var onDraftChange: (String) -> Void = { _ in }
  var onAttachmentsChange: ([PromptAttachment]) -> Void = { _ in }
  /// Tab in an empty draft moves into a question Claude asked. Returns whether it did.
  var onTabOut: () -> Bool = { false }
  /// Esc in the draft. Returns whether it had something to cancel.
  var onCancel: () -> Bool = { false }
  static let cornerRadius = 20.0

  /// A turn is running, so an empty draft turns Send into Stop.
  var isBusy = false {
    didSet {
      guard isBusy != oldValue else { return }

      updateSend()
    }
  }

  /// Another process has the session open, so nothing can be typed, attached or sent.
  var isLocked = false {
    didSet {
      guard isLocked != oldValue else { return }

      editor.isEditable = !isLocked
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
      onAttachmentsChange(newValue)
    }
  }

  /// The text the prompt takes the keyboard in.
  var textView: NSTextView {
    guard let textView = editor.textView else { fatalError("The prompt's editor built no text view") }

    return textView
  }

  var draft: String {
    get { editor.text }
    set { editor.replace(NSRange(location: 0, length: (editor.text as NSString).length), with: newValue, caret: (newValue as NSString).length) }
  }

  /// Drops the draft's first `length` characters and leaves the caret in the text it was in.
  func consumePrefix(_ length: Int) {
    let text = editor.text
    let prefix = NSRange(text.startIndex..<text.index(text.startIndex, offsetBy: min(length, text.count)), in: text)
    editor.replace(prefix, with: "", caret: max(textView.selectedRange().location - prefix.length, 0))
  }

  var placeholder = "" {
    didSet { showPlaceholder() }
  }

  /// The CLI's guess at the next prompt, shown in place of the placeholder. Tab in an empty draft takes it.
  var suggestion: String? {
    didSet { showPlaceholder() }
  }

  private func showPlaceholder() {
    let text = suggestion ?? placeholder
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    editor.placeholder = NSAttributedString(string: text, attributes: [.font: PromptEditor.font, .foregroundColor: NSColor.placeholderTextColor, .paragraphStyle: style])
    textView.setAccessibilityPlaceholderValue(text)
  }

  /// One line of text, with the editor's extra line spacing.
  private static let lineHeight = ceil(PromptEditor.font.ascender - PromptEditor.font.descender + PromptEditor.font.leading) + 4
  private static let oneLineHeight = 30.0
  private static let padding = 6.0
  /// The field's height with one line of draft.
  static let restingHeight = oneLineHeight + padding * 2 + PromptBar.height
  private lazy var height = heightAnchor.constraint(equalToConstant: Self.restingHeight)
  private lazy var textAtTop = editor.topAnchor.constraint(equalTo: editor.superview!.topAnchor, constant: Self.padding)
  private lazy var textBelowStrip = editor.topAnchor.constraint(equalTo: attachmentStrip.bottomAnchor, constant: Self.stripGap)
  private static let stripGap = 4.0
  private var isDraftEmpty: Bool { editor.text.allSatisfy(\.isWhitespace) && attachments.isEmpty }
  private var stops: Bool { isBusy && isDraftEmpty }

  init() {
    super.init(frame: .zero)
    let glass = NSGlassEffectView()
    let content = NSView()

    editor.onCommand = { [unowned self] command in perform(command) }
    // Copied files, a copied image with no text, or long text become attachments, from Paste and Paste and Match Style alike.
    editor.onPaste = { [unowned self] pasteboard in attach(from: pasteboard, textWins: true) }
    editor.onDropFiles = { [unowned self] urls in attachFiles(urls) }
    editor.onChange = { [unowned self] in draftChanged() }
    attachmentStrip.onRemove = { [unowned self] id in attachments.removeAll { $0.id == id } }
    attachmentStrip.isHidden = true
    textView.setAccessibilityLabel(String(localized: .promptLabel))

    bar.attach.target = self
    bar.attach.action = #selector(chooseAttachments)
    bar.send.target = self
    bar.send.action = #selector(pressSend)

    glass.cornerRadius = Self.cornerRadius
    glass.contentView = content
    glass.translatesAutoresizingMaskIntoConstraints = false
    addSubview(glass)

    for view in [attachmentStrip, editor, bar] {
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
      editor.bottomAnchor.constraint(equalTo: bar.topAnchor),
      editor.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
      editor.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
      bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Self.padding)
    ])

    // The text rewraps when the field's width changes, which changes the height it needs.
    NotificationCenter.default.addObserver(self, selector: #selector(fitHeight), name: NSView.frameDidChangeNotification, object: editor)
    updateSend()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptField is built in code") }

  /// A click in the container's padding or the row's empty space lands in the text.
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(textView)
  }

  private func draftChanged() {
    onDraftChange(editor.text)
    fitHeight()
    updateSend()
  }

  /// Return sends and Tab in an empty draft moves into a question or takes the suggestion. Shift-Return goes to the editor, which continues
  /// a list; Option-Return arrives as `insertNewlineIgnoringFieldEditor`, a plain newline.
  private func perform(_ command: Selector) -> Bool {
    switch command {
    case #selector(NSResponder.insertNewline(_:)):
      if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }

      if !isLocked { onSend() }

      return true
    case #selector(NSResponder.insertTab(_:)):
      guard editor.text.isEmpty else { return false }

      if onTabOut() { return true }

      guard let suggestion else { return false }

      textView.insertText(suggestion, replacementRange: textView.selectedRange())
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      return onCancel()
    default:
      return false
    }
  }

  /// A file already attached, by any drop, paste or pick, such as a tile dragged from the strip back onto the draft, is not attached twice.
  @discardableResult
  func attach(_ new: [PromptAttachment]) -> Bool {
    guard !new.isEmpty, !isLocked else { return false }

    attachments = PromptAttachment.adding(new, to: attachments)
    return true
  }

  /// Files attach once read and scaled off the main thread.
  @discardableResult
  func attachFiles(_ urls: [URL]) -> Bool {
    guard !urls.isEmpty, !isLocked else { return false }

    Task { attach(await PromptAttachment.loading(urls)) }
    return true
  }

  /// The files, image or long text a paste or drop carries.
  func attach(from pasteboard: NSPasteboard, textWins: Bool) -> Bool {
    let urls = PromptAttachment.fileURLs(on: pasteboard)
    guard urls.isEmpty else { return attachFiles(urls) }

    return attach(PromptAttachment.read(from: pasteboard, textWins: textWins))
  }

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

      attachFiles(panel.urls)
    }
  }

  @objc private func fitHeight() {
    let inset = PromptEditor.inset * 2
    var text = max(editor.contentHeight, Self.oneLineHeight)

    // Once the draft wraps, the field keeps an empty line's room below it.
    if text > Self.oneLineHeight + 1 { text += Self.lineHeight }

    text = min(text, Self.lineHeight * 8 + inset)
    let strip = attachments.isEmpty ? 0 : 6 + PromptAttachmentStrip.tileSize + Self.stripGap
    let wanted = ceil(text) + Self.padding * 2 + PromptBar.height + strip

    if height.constant != wanted { height.constant = wanted }
  }
}
