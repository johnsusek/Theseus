import AppKit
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
  private lazy var lineNumbers = LineNumberRuler(scrollView: self, textView: textView)
  /// Shows the line numbers while the pointer is over the view.
  private lazy var hover = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
  /// Long lines wrap at the view's edge. Off, they run on and the view scrolls sideways.
  var wrapsLines = true {
    didSet {
      guard wrapsLines != oldValue else { return }

      hasHorizontalScroller = !wrapsLines
      textView.isHorizontallyResizable = !wrapsLines
      textView.textContainer?.widthTracksTextView = wrapsLines
      guard wrapsLines else {
        textView.textContainer?.size.width = .greatestFiniteMagnitude
        return
      }

      // The text view keeps the width of its longest line until it is given the visible width again.
      let insets = contentView.contentInsets
      textView.setFrameSize(NSSize(width: max(contentView.bounds.width - insets.left - insets.right, 0), height: textView.frame.height))
    }
  }

  init() {
    super.init(frame: .zero)

    hasVerticalScroller = true
    automaticallyAdjustsContentInsets = false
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
    textView.usesRuler = false
    textView.textContainerInset = NSSize(width: 6, height: 12)
    textView.textContainer?.lineFragmentPadding = 0
    textView.isVerticallyResizable = true
    textView.autoresizingMask = [.width]
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.textContainer?.widthTracksTextView = true
    textView.backgroundColor = .textBackgroundColor
    textView.delegate = self
    textView.onCompositionEnd = { [weak self] in
      self?.highlight()
      self?.markChanges()
    }
    textView.onCurrentLineChange = { [weak self] in self?.lineNumbers.textMoved() }
    textView.setAccessibilityLabel(String(localized: .Components.viewerFile))
    verticalRulerView = lineNumbers
    hasVerticalRuler = true
    rulersVisible = true
    addTrackingArea(hover)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerSourceView is built in code") }

  private var attributes: [NSAttributedString.Key: Any] {
    [.font: TranscriptStyle.code, .foregroundColor: NSColor.labelColor, .paragraphStyle: TranscriptStyle.paragraph(lineSpacing: TranscriptStyle.codeLineSpacing)]
  }

  func show(_ text: String, language: String?, keepingScroll: Bool) {
    self.language = language
    let origin = keepingScroll ? contentView.bounds.origin : NSPoint(x: -contentView.contentInsets.left, y: -contentInsets.top)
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
    numberLines()
    highlight()
    markChanges()
  }

  /// Counts the lines again. The ruler changes width for a longer last number, and the text keeps its place beside it.
  private func numberLines() {
    let width = lineNumbers.ruleThickness
    lineNumbers.textChanged()
    guard lineNumbers.ruleThickness != width else { return }

    tile()
    contentView.scroll(to: NSPoint(x: contentView.bounds.minX + width - lineNumbers.ruleThickness, y: contentView.bounds.minY))
    reflectScrolledClipView(contentView)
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
    editingUndo.setActionName(String(localized: .Components.viewerEditorDiskChange))
    textView.breakUndoCoalescing()
    contentView.scroll(to: origin)
    reflectScrolledClipView(contentView)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    highlight()
  }

  override func reflectScrolledClipView(_ clipView: NSClipView) {
    super.reflectScrolledClipView(clipView)

    if hasVerticalRuler { lineNumbers.textMoved() }
  }

  override func mouseEntered(with event: NSEvent) {
    guard event.trackingArea === hover else { return super.mouseEntered(with: event) }

    lineNumbers.showsNumbers = true
  }

  override func mouseExited(with event: NSEvent) {
    guard event.trackingArea === hover else { return super.mouseExited(with: event) }

    lineNumbers.showsNumbers = false
  }

  /// The pointer can already be over the view when it shows, which sends no event.
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard let window else { return }

    lineNumbers.showsNumbers = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
  }

  func textDidChange(_ notification: Notification) {
    guard !updatingStorage else { return }

    numberLines()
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
    textView.lineMarks = []
    let text = textView.string
    guard let diffBase, text.utf8.count <= Self.largestHighlight, diffBase.utf8.count <= Self.largestHighlight else { return }

    marking = Task { [weak self] in
      do {
        if delay > .zero { try await Task.sleep(for: delay) }
      } catch {
        return
      }

      guard !Task.isCancelled else { return }

      let comparison = Task.detached(priority: .userInitiated) { lineChanges(of: text, from: diffBase) }
      let marks = await withTaskCancellationHandler {
        await comparison.value
      } onCancel: {
        comparison.cancel()
      }
      guard let self, !Task.isCancelled, !textView.hasMarkedText() else { return }

      textView.lineMarks = marks
    }
  }

  private func highlight(after delay: Duration = .zero) {
    coloring?.cancel()
    guard let language else { return }

    coloring = Task { [weak self] in
      do {
        if delay > .zero { try await Task.sleep(for: delay) }
      } catch {
        return
      }

      guard let self, !Task.isCancelled, !textView.hasMarkedText() else { return }

      let text = textView.string
      let colors = text.utf8.count <= Self.largestHighlight ? await CodeHighlighter.editorRuns(text, language: language) : []
      guard !Task.isCancelled, !textView.hasMarkedText(), let storage = textView.textStorage else { return }

      // The colors drop the layout, so a file opened at a line, whose selection is on screen, gets it back or the line would move.
      let selection = textView.selectedRange()
      let isRevealed = delay == .zero && selection.length > 0

      updatingStorage = true
      storage.beginEditing()
      storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: 0, length: storage.length))

      for (range, color) in colors { storage.addAttribute(.foregroundColor, value: color, range: range) }

      storage.endEditing()
      updatingStorage = false

      if isRevealed { textView.layOut(through: selection.upperBound) }
    }
  }
}

final class ViewerSourceTextView: NSTextView {
  var onCompositionEnd: () -> Void = {}
  var lineMarks: [(range: NSRange, change: LineChange)] = [] {
    didSet { needsDisplay = true }
  }
  /// The caret moved to another line, or the line stopped or started being highlighted.
  var onCurrentLineChange: () -> Void = {}

  override var isEditable: Bool {
    didSet { currentLineChanged() }
  }

  /// Where the caret's line starts, while the view is edited and nothing is selected.
  var currentLine: NSRange? {
    guard isEditable, selectedRange().length == 0, let text = textStorage?.mutableString else { return nil }

    return text.paragraphRange(for: selectedRange())
  }

  /// The full width of the caret's line, with every row it wraps to.
  var currentLineFrame: NSRect? {
    guard let currentLine, let layout = textLayoutManager, let content = layout.textContentManager else { return nil }

    var rows = NSRect.null

    // A text that ends in a line break has an empty last line, which is the last row of the fragment before it. An empty text has no
    // fragment.
    if currentLine.length == 0 {
      layout.enumerateTextSegments(in: NSTextRange(location: content.documentRange.endLocation), type: .standard, options: []) { _, frame, _, _ in
        rows = frame
        return false
      }
    } else if let location = content.location(content.documentRange.location, offsetBy: currentLine.location), let fragment = layout.textLayoutFragment(for: location) {
      let frame = fragment.layoutFragmentFrame
      let bottom = fragment.textLineFragments.last { $0.characterRange.length > 0 }?.typographicBounds.maxY ?? frame.height
      rows = NSRect(x: 0, y: frame.minY, width: 0, height: bottom)
    }

    guard !rows.isNull else { return nil }

    return NSRect(x: 0, y: rows.minY + textContainerOrigin.y, width: bounds.width, height: rows.height)
  }

  override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    currentLineChanged()
  }

  private func currentLineChanged() {
    needsDisplay = true
    onCurrentLineChange()
  }

  /// Fills the full width of the caret's line and of each marked line behind its text.
  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)

    if let currentLineFrame, currentLineFrame.intersects(rect) {
      NSColor.quaternarySystemFill.setFill()
      currentLineFrame.fill()
    }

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

  /// With nothing selected, Cut takes the caret's whole line.
  override func cut(_ sender: Any?) {
    if selectedRange().length == 0, let text = textStorage?.mutableString { setSelectedRange(text.paragraphRange(for: selectedRange())) }

    super.cut(sender)
  }

  override func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if !isEditable, item.action == Selector(("undo:")) || item.action == Selector(("redo:")) { return false }

    if item.action == #selector(cut(_:)), selectedRange().length == 0 { return isEditable && textStorage?.length != 0 }

    return super.validateMenuItem(item)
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
