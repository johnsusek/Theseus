import AppKit
import Highlighter
import TheseusCore
import TheseusRenderer

/// AppKit owns the selection, input and undo history. Syntax colors only change text attributes.
final class ViewerSourceView: NSScrollView, NSTextViewDelegate {
  static let largestHighlight = 512_000
  let textView = ViewerSourceTextView(usingTextLayoutManager: true)
  private let editingUndo = UndoManager()
  private var language: String?
  private var coloring: Task<Void, Never>?
  private var marking: Task<Void, Never>?
  /// The committed text the changed lines are marked against, nil for no marks.
  var diffBase: String? {
    didSet { markChanges() }
  }
  private var updatingStorage = false
  var onEdit: (String) -> Void = { _ in }
  var menuItems: () -> [NSMenuItem] = { [] }

  init() {
    super.init(frame: .zero)

    hasVerticalScroller = true
    documentView = textView
    textView.isEditable = false
    textView.isRichText = false
    textView.importsGraphics = false
    textView.allowsUndo = true
    textView.usesFindBar = true
    textView.isIncrementalSearchingEnabled = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isContinuousSpellCheckingEnabled = false
    textView.smartInsertDeleteEnabled = false
    textView.textContainerInset = NSSize(width: 12, height: 12)
    textView.isVerticallyResizable = true
    textView.autoresizingMask = [.width]
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.textContainer?.widthTracksTextView = true
    textView.backgroundColor = .textBackgroundColor
    textView.delegate = self
    textView.onCompositionEnd = { [weak self] in self?.highlight() }
    textView.setAccessibilityLabel(String(localized: .viewerFile))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerSourceView is built in code") }

  private var attributes: [NSAttributedString.Key: Any] {
    [.font: TranscriptStyle.code, .foregroundColor: NSColor.labelColor, .paragraphStyle: TranscriptStyle.paragraph(lineSpacing: TranscriptStyle.codeLineSpacing)]
  }

  func show(_ text: String, language: String?, keepingScroll: Bool) {
    self.language = language
    let origin = keepingScroll ? contentView.bounds.origin : .zero
    let selection = keepingScroll ? textView.selectedRange() : NSRange(location: 0, length: 0)

    updatingStorage = true
    textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
    updatingStorage = false
    let end = text.utf16.count
    let start = min(selection.location, end)
    textView.setSelectedRange(NSRange(location: start, length: min(selection.length, end - start)))
    textView.typingAttributes = attributes
    editingUndo.removeAllActions()
    contentView.scroll(to: origin)
    reflectScrolledClipView(contentView)
    highlight()
    markChanges()
  }

  /// Applies a change on disk as one undoable edit over the span that differs, so Undo brings the old text back. Compares Unicode scalars,
  /// since `String` equality calls canonically equivalent text unchanged.
  func reload(_ text: String) {
    let oldScalars = Array(textView.string.unicodeScalars)
    let newScalars = Array(text.unicodeScalars)
    let prefix = zip(oldScalars, newScalars).prefix { $0 == $1 }.count
    let suffix = zip(oldScalars[prefix...].reversed(), newScalars[prefix...].reversed()).prefix { $0 == $1 }.count
    let utf16Length = { (scalars: ArraySlice<Unicode.Scalar>) in scalars.reduce(0) { $0 + $1.utf16.count } }
    let range = NSRange(location: utf16Length(oldScalars[..<prefix]), length: utf16Length(oldScalars[prefix..<(oldScalars.count - suffix)]))
    var scalars = String.UnicodeScalarView()
    scalars.append(contentsOf: newScalars[prefix..<(newScalars.count - suffix)])
    let replacement = String(scalars)
    guard range.length > 0 || !replacement.isEmpty else { return }

    let origin = contentView.bounds.origin
    textView.breakUndoCoalescing()
    guard textView.shouldChangeText(in: range, replacementString: replacement) else { return }

    textView.textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: replacement, attributes: attributes))
    textView.didChangeText()
    editingUndo.setActionName(String(localized: .viewerEditorDiskChange))
    textView.breakUndoCoalescing()
    contentView.scroll(to: origin)
    reflectScrolledClipView(contentView)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    highlight()
  }

  func textDidChange(_ notification: Notification) {
    guard !updatingStorage else { return }

    onEdit(textView.string)
    highlight(after: .milliseconds(150))
    markChanges(after: .milliseconds(150))
  }

  func undoManager(for view: NSTextView) -> UndoManager? { editingUndo }

  func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
    let items = menuItems()

    if !items.isEmpty { menu.addItem(.separator()) }

    items.forEach(menu.addItem)
    return menu
  }

  private func markChanges(after delay: Duration = .zero) {
    marking?.cancel()
    guard let diffBase, textView.string.utf8.count <= Self.largestHighlight else {
      textView.lineMarks = []
      return
    }

    marking = Task { [weak self] in
      if delay > .zero { try? await Task.sleep(for: delay) }

      guard let self, !Task.isCancelled else { return }

      textView.lineMarks = lineChanges(of: textView.string, from: diffBase)
    }
  }

  private func highlight(after delay: Duration = .zero) {
    coloring?.cancel()
    guard let language else { return }

    coloring = Task { [weak self] in
      if delay > .zero { try? await Task.sleep(for: delay) }

      guard let self, !Task.isCancelled, !textView.hasMarkedText() else { return }

      let text = textView.string
      let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      let colors = text.utf8.count <= Self.largestHighlight ? await ViewerSourceColors.shared.colors(for: text, language: language, dark: isDark) : [:]
      guard !Task.isCancelled, !textView.hasMarkedText(), let storage = textView.textStorage else { return }

      updatingStorage = true
      storage.beginEditing()
      storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: 0, length: storage.length))

      for (color, ranges) in colors {
        let foreground = NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)

        for range in ranges { storage.addAttribute(.foregroundColor, value: foreground, range: range) }
      }

      storage.endEditing()
      updatingStorage = false
    }
  }
}

final class ViewerSourceTextView: NSTextView {
  var onCompositionEnd: () -> Void = {}
  var lineMarks: [(range: NSRange, change: LineChange)] = [] {
    didSet { needsDisplay = true }
  }

  /// Fills the full width of each marked line behind its text.
  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    guard let layout = textLayoutManager, let content = layout.textContentManager else { return }

    for mark in lineMarks {
      guard let location = content.location(content.documentRange.location, offsetBy: mark.range.location), let fragment = layout.textLayoutFragment(for: location) else { continue }

      var frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: textContainerOrigin.y)
      frame.origin.x = 0
      frame.size.width = bounds.width
      guard frame.intersects(rect) else { continue }

      mark.change.color.setFill()
      frame.fill()
    }
  }

  override func unmarkText() {
    let wasComposing = hasMarkedText()
    super.unmarkText()

    if wasComposing { onCompositionEnd() }
  }

  override func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if !isEditable, item.action == Selector(("undo:")) || item.action == Selector(("redo:")) { return false }

    return super.validateMenuItem(item)
  }
}

/// Keep the JavaScript context and theme confined to one worker. Only plain color values cross to the view.
private actor ViewerSourceColors {
  struct Color: Hashable, Sendable {
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat
    let alpha: CGFloat
  }

  static let shared = ViewerSourceColors()
  private var darkTheme: Bool?
  private lazy var highlighter: Highlighter? = {
    guard let highlighter = Highlighter() else {
      log.error("HighlighterSwift could not load the Viewer's syntax colors")
      return nil
    }

    highlighter.ignoreIllegals = true
    return highlighter
  }()

  func colors(for source: String, language: String, dark: Bool) -> [Color: [NSRange]] {
    guard !source.isEmpty, !Task.isCancelled, let highlighter else { return [:] }

    if darkTheme != dark {
      guard highlighter.setTheme(dark ? "atom-one-dark" : "atom-one-light") else {
        log.error("HighlighterSwift could not load the Viewer's syntax theme")
        return [:]
      }

      darkTheme = dark
    }

    guard let colored = highlighter.highlight(source, as: language), colored.string.utf8.elementsEqual(source.utf8) else {
      log.error("HighlighterSwift could not color \(language, privacy: .public) without changing its text")
      return [:]
    }

    var colors: [Color: [NSRange]] = [:]

    colored.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: colored.length)) { foreground, range, _ in
      guard let color = (foreground as? NSColor)?.usingColorSpace(.sRGB) else { return }

      colors[Color(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: color.alphaComponent), default: []].append(range)
    }

    return colors
  }
}

private extension LineChange {
  var color: NSColor {
    switch self {
    case .added: .systemGreen.withAlphaComponent(0.18)
    case .changed: .systemOrange.withAlphaComponent(0.18)
    case .deleted: .systemRed.withAlphaComponent(0.25)
    }
  }
}
