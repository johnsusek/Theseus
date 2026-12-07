import AppKit
import Highlighter

/// AppKit owns the selection, input and undo history. Syntax colors only change text attributes.
final class ViewerSourceView: NSScrollView, NSTextViewDelegate {
  static let largestHighlight = 512_000
  let textView = ViewerSourceTextView(usingTextLayoutManager: true)
  private let editingUndo = UndoManager()
  private(set) var language: String?
  private var coloring: Task<Void, Never>?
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

  func show(_ text: String, language: String?, keepingScroll: Bool) {
    self.language = language
    let origin = keepingScroll ? contentView.bounds.origin : .zero
    let selection = keepingScroll ? textView.selectedRange() : NSRange(location: 0, length: 0)
    let attributes: [NSAttributedString.Key: Any] = [
      .font: TranscriptStyle.code,
      .foregroundColor: NSColor.labelColor,
      .paragraphStyle: TranscriptStyle.paragraph(lineSpacing: TranscriptStyle.codeLineSpacing)
    ]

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
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    highlight()
  }

  func textDidChange(_ notification: Notification) {
    guard !updatingStorage else { return }

    onEdit(textView.string)
    highlight(after: .milliseconds(150))
  }

  func undoManager(for view: NSTextView) -> UndoManager? { editingUndo }

  func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
    let items = menuItems()

    if !items.isEmpty { menu.addItem(.separator()) }

    items.forEach(menu.addItem)
    return menu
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
  var onFind: (Any?) -> Void = { _ in }
  var onCompositionEnd: () -> Void = {}

  override func performTextFinderAction(_ sender: Any?) { onFind(sender) }

  override func unmarkText() {
    let wasComposing = hasMarkedText()
    super.unmarkText()

    if wasComposing { onCompositionEnd() }
  }

  override func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(performTextFinderAction(_:)), let action = NSTextFinder.Action(rawValue: item.tag) {
      return [.showFindInterface, .nextMatch, .previousMatch, .hideFindInterface].contains(action)
    }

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
