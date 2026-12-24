import AppKit
import TheseusRenderer

/// Where a text's lines start, in UTF-16 units, to number the lines its layout shows. A text that ends in a line break has an empty last
/// line.
struct LineStarts {
  private var offsets = [0]
  var count: Int { offsets.count }

  init(_ text: NSString) {
    var end = 0
    var contentsEnd = 0

    while end < text.length {
      text.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: end, length: 0))

      if contentsEnd < end { offsets.append(end) }
    }
  }

  /// The number of the line that holds `offset`, counting from one.
  func line(at offset: Int) -> Int {
    var low = 0
    var high = offsets.count

    while low < high {
      let middle = (low + high) / 2

      if offsets[middle] <= offset { low = middle + 1 } else { high = middle }
    }

    return low
  }
}

/// Line numbers beside a source view's text, in its scroll view's vertical ruler. Text scrolled sideways passes under the ruler, so a box
/// fills it, and the numbers are a view of their own, which fades in and out over the box. The ruler leaves `draw(_:)` to AppKit: a
/// ruler that draws for itself stops the text view drawing its text.
final class LineNumberRuler: NSRulerView {
  /// The space before the numbers. The text view's own inset follows them.
  private static let leading = 6.0
  private let background = NSBox()
  private let numbers: LineNumbers
  var showsNumbers = false {
    didSet { if showsNumbers != oldValue { numbers.animator().alphaValue = showsNumbers ? 1 : 0 } }
  }

  init(scrollView: NSScrollView, textView: ViewerSourceTextView) {
    numbers = LineNumbers(textView: textView)
    super.init(scrollView: scrollView, orientation: .verticalRuler)

    clientView = textView
    background.boxType = .custom
    background.borderWidth = 0
    background.titlePosition = .noTitle
    background.fillColor = .textBackgroundColor
    background.frame = bounds
    background.autoresizingMask = [.width, .height]
    addSubview(background)
    numbers.frame = bounds
    numbers.autoresizingMask = [.width, .height]
    numbers.alphaValue = 0
    addSubview(numbers)
    textChanged()
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("LineNumberRuler is built in code") }

  /// Counts the lines again, and makes room for the last one's number.
  func textChanged() {
    numbers.lines = LineStarts(numbers.textView.textStorage?.mutableString ?? "")
    let thickness = Self.leading + (LineNumbers.digitWidth * CGFloat(max(String(numbers.lines.count).count, 2))).rounded(.up)

    if thickness != ruleThickness { ruleThickness = thickness }

    textMoved()
  }

  /// The text scrolled or its lines changed height.
  func textMoved() { numbers.needsDisplay = true }
}

/// The numbers themselves, each on the baseline of its line's first row.
private final class LineNumbers: NSView {
  private static let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize(for: .mini), weight: .regular)
  private static let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
  private static let currentAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
  static let digitWidth = ("0" as NSString).size(withAttributes: attributes).width
  /// A row of the text without its line spacing.
  private static let rowHeight = NSLayoutManager().defaultLineHeight(for: TranscriptStyle.code)
  let textView: ViewerSourceTextView
  var lines = LineStarts("")

  override var isFlipped: Bool { true }

  init(textView: ViewerSourceTextView) {
    self.textView = textView
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("LineNumbers is built in code") }

  override func draw(_ dirtyRect: NSRect) {
    guard let layout = textView.textLayoutManager, let content = layout.textContentManager, let viewport = layout.textViewportLayoutController.viewportRange else { return }

    let origin = textView.textContainerOrigin
    let shown = convert(dirtyRect, to: textView)
    var number = lines.line(at: content.offset(from: content.documentRange.location, to: viewport.location))
    let current = textView.currentLine.map { lines.line(at: $0.location) }

    // The text view lays out the fragments of its viewport, which covers what the ruler shows, before the window draws, so the numbers
    // follow those rather than laying out text while the window draws.
    layout.enumerateTextLayoutFragments(from: viewport.location) { fragment in
      guard fragment.state == .layoutAvailable else { return false }

      let top = fragment.layoutFragmentFrame.minY + origin.y
      guard top < shown.maxY else { return false }

      // A text that ends in a line break has an empty row after its last line's rows, which is a line of its own. A row's line spacing
      // is above it, but inside it when the line is empty, so the baseline is measured from the row's bottom, which is the same in both.
      for (row, line) in fragment.textLineFragments.enumerated() where row == 0 || line.characterRange.length == 0 {
        let baseline = convert(NSPoint(x: 0, y: top + line.typographicBounds.maxY - Self.rowHeight + line.glyphOrigin.y), from: textView).y
        let label = NSAttributedString(string: String(number), attributes: number == current ? Self.currentAttributes : Self.attributes)

        label.draw(at: NSPoint(x: bounds.maxX - label.size().width, y: baseline - Self.font.ascender))
        number += 1
      }

      return true
    }
  }
}
