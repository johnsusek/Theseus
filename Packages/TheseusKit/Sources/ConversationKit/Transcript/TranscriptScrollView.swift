import AppKit

/// Manages the transcript's position while the text grows, the column changes width and the reader scrolls.
final class TranscriptScrollView: NSScrollView {
  /// The reader's place: following the end, or at a line, named by its first character, with the view's top `below` that line's.
  enum Position {
    case end
    case line(offset: Int, below: CGFloat)
  }

  private let textView: TranscriptTextView
  private let clip = TranscriptClipView()
  private(set) var isPinned = true {
    didSet { showJumpButton() }
  }
  /// Floats over the bottom right corner while the reader is scrolled up, as in Xcode's console.
  private let jumpButton = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: String(localized: .transcriptScrollToBottom)) ?? NSImage(), target: nil, action: nil)
  /// While the view scrolls itself to the end or to a kept place, which is not the reader scrolling.
  private var isPlacing = false
  private var clipSize = NSSize.zero
  private var clipTop = 0.0
  var onDocumentResize: () -> Void = {}
  var onApproachEdge: () -> Void = {}
  var onJumpToBottom: () -> Void = {}
  var hasLaterTurns = false {
    didSet {
      if hasLaterTurns { isPinned = false }
      showJumpButton()
    }
  }
  /// Neither holds before the view has a height, or a backfill would load every turn into it.
  var isNearTop: Bool { clip.bounds.height > 0 && clip.bounds.minY + contentInsets.top < clip.bounds.height / 2 }
  var isNearBottom: Bool { clip.bounds.height > 0 && clip.bottomOrigin - clip.bounds.minY < clip.bounds.height / 2 }

  init(textView: TranscriptTextView) {
    self.textView = textView
    super.init(frame: .zero)
    contentView = clip
    documentView = textView
    drawsBackground = false
    hasVerticalScroller = true
    // A wheel notch moves a scroll view 10 points by default, half a line of the transcript's text. This is a web view's step.
    verticalLineScroll = 40
    automaticallyAdjustsContentInsets = false
    autoresizingMask = [.width, .height]
    clip.postsBoundsChangedNotifications = true
    jumpButton.bezelStyle = .glass
    jumpButton.borderShape = .circle
    jumpButton.controlSize = .extraLarge
    jumpButton.toolTip = String(localized: .transcriptScrollToBottom)
    jumpButton.target = self
    jumpButton.action = #selector(jumpToBottom(_:))
    jumpButton.isHidden = true
    addSubview(jumpButton)

    NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.boundsDidChangeNotification, object: clip)
    NotificationCenter.default.addObserver(self, selector: #selector(documentResized), name: NSView.frameDidChangeNotification, object: textView)

    // The text view's own scroll back to its old viewport, after its frame changes, is not the reader scrolling.
    textView.aroundResize = { [unowned self] change in
      placing(change)

      if isPinned { scrollToBottom() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TranscriptScrollView is built in code") }

  /// The scroll view lays out its own parts by frame, so the button sits by frame above the bottom inset.
  override func tile() {
    super.tile()
    let size = jumpButton.fittingSize
    let y = isFlipped ? bounds.height - contentInsets.bottom - 12 - size.height : contentInsets.bottom + 12
    jumpButton.frame = NSRect(origin: NSPoint(x: bounds.width - 20 - size.width, y: y), size: size)
  }

  override func setFrameSize(_ newSize: NSSize) {
    guard newSize.width != frame.width else { return super.setFrameSize(newSize) }

    keepingReadingLine { super.setFrameSize(newSize) }
  }

  // The transcript sets the top inset for the bar. Closing Find leaves a caret in place of the selected match.
  override var isFindBarVisible: Bool {
    didSet {
      superview?.needsLayout = true
      guard oldValue, !isFindBarVisible else { return }

      textView.setSelectedRange(NSRange(location: textView.selectedRange().location, length: 0))
    }
  }

  /// AppKit moves the clip to hold the text still when an inset changes, which is not the reader scrolling.
  func setInsets(top: CGFloat? = nil, scrollerTop: CGFloat? = nil, bottom: CGFloat? = nil) {
    placing {
      if let top { contentInsets.top = top }
      if let scrollerTop { scrollerInsets.top = scrollerTop }
      if let bottom { contentInsets.bottom = bottom }
      tile()
    }

    if isPinned { followBottom() }
  }

  /// The line at the top of the view, below the toolbar, or the end while following it.
  var position: Position {
    guard !isPinned, let layout = textView.textLayoutManager, let content = textView.textContentStorage else { return .end }

    let top = clip.bounds.minY + contentInsets.top - textView.textContainerOrigin.y
    guard let fragment = layout.textLayoutFragment(for: CGPoint(x: 0, y: max(0, top))) else { return .end }

    let frame = fragment.layoutFragmentFrame
    let line = fragment.textLineFragments.first { frame.minY + $0.typographicBounds.maxY > top } ?? fragment.textLineFragments.last
    let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location) + (line?.characterRange.location ?? 0)
    return .line(offset: start, below: top - frame.minY - (line?.typographicBounds.minY ?? 0))
  }

  func restorePosition(_ position: Position) {
    guard case .line(let offset, let below) = position else {
      if !hasLaterTurns { followBottom() }
      return
    }

    isPinned = false
    if !showLine(at: offset, below: below), !hasLaterTurns { return followBottom() }

    isPinned = !hasLaterTurns && clip.isAtBottom
  }

  func keepingReadingLine(_ change: () -> Void) { keepingReadingLine(change, anchor: { $0 }, find: { $0 }) }

  /// Runs a change to the column's width and puts the line that was at the top back there once the text has wrapped again.
  /// For a change that also edits the text, `anchor` names the line's first character in a way the edit keeps, and `find` turns that back into a character.
  /// While the text wraps, TextKit 2 estimates it shorter and the clip moves up to the estimated end, which is not the reader scrolling there.
  func keepingReadingLine<Anchor>(_ change: () -> Void, anchor: (Int) -> Anchor?, find: (Anchor) -> Int?) {
    var kept: (anchor: Anchor, below: CGFloat)?

    if case .line(let offset, let below) = position, let anchor = anchor(offset) { kept = (anchor, below) }

    placing(change)

    guard let kept, let offset = find(kept.anchor) else {
      if isPinned { followBottom() }
      return
    }

    showLine(at: offset, below: kept.below)
  }

  /// Runs a change with clip moves not counted as the reader scrolling. Nests, since a width change resizes the text view inside it.
  private func placing(_ change: () -> Void) {
    let wasPlacing = isPlacing
    isPlacing = true
    change()
    isPlacing = wasPlacing
  }

  /// A click that changes the text holds the row in place.
  func beginPreservingPosition() { isPinned = false }

  func endPreservingPosition() {
    settleClip()
    isPinned = !hasLaterTurns && clip.isAtBottom
  }

  func contentChanged(wasEmpty: Bool) {
    guard isPinned else { return settleClip() }

    if wasEmpty {
      followBottom()
    } else {
      scrollToBottom()
    }
  }

  /// TextKit 2 estimates the height of text it has not laid out, so the end moves down once the last screen is laid out.
  /// Scroll and lay out again until the end holds still.
  /// Laying out the viewport can grow the text, which moves the clip to the new end from inside the layout, so the loop ends
  /// only once a layout leaves the clip where it was. It lays out at least once, since the clip may have moved there earlier.
  func followBottom() {
    isPinned = true

    for _ in 0..<8 {
      if abs(clip.bounds.minY - clip.bottomOrigin) > 0.5 { scrollClip(to: clip.bottomOrigin) }

      let top = clip.bounds.minY
      textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
      guard abs(clip.bounds.minY - top) > 0.5 || abs(clip.bounds.minY - clip.bottomOrigin) > 0.5 else { return }
    }
  }

  /// Text shorter than the view rests on its bottom, so a change in its length moves the one place the clip may rest, while the text
  /// view's frame, as tall as the view, stays the same and nothing moves the clip. Left there, AppKit's wheel animation creeps it back
  /// a few points on every wheel event, whichever way the wheel turns.
  /// Text that grew past the view's old place is only estimated until the clip shows it, so settle and lay out until the place holds.
  private func settleClip() {
    for _ in 0..<8 {
      let origin = clip.constrainBoundsRect(clip.bounds).minY
      guard abs(origin - clip.bounds.minY) > 0.5 else { return }

      scrollClip(to: origin)
      textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }
  }

  @objc private func jumpToBottom(_ sender: Any?) { onJumpToBottom() }

  override func scrollWheel(with event: NSEvent) {
    let origin = clip.bounds.origin
    super.scrollWheel(with: event)

    if clip.bounds.origin == origin,
       (event.scrollingDeltaY > 0 && isNearTop || event.scrollingDeltaY < 0 && hasLaterTurns && isNearBottom) { onApproachEdge() }
  }

  /// Shown only while more than a few lines sit below the view.
  private func showJumpButton() {
    let hidden = !hasLaterTurns && (isPinned || clip.bottomOrigin - clip.bounds.minY < 60)
    guard jumpButton.isHidden != hidden else { return }

    jumpButton.isHidden = hidden
  }

  func reveal(_ top: CGFloat) {
    if top < clip.bounds.minY + contentInsets.top { textView.scroll(NSPoint(x: 0, y: top - 8 - contentInsets.top)) }
  }

  func showAtTop(_ top: CGFloat) {
    isPinned = false
    textView.scroll(NSPoint(x: 0, y: max(0, top - 8) - contentInsets.top))
  }

  @objc private func documentResized() {
    onDocumentResize()

    if isPinned { scrollToBottom() }
  }

  /// TextKit 2 only estimates where text it has not laid out sits and how tall the document is, so a place kept as a distance from
  /// the top comes back wrong. The line is found by its character and scrolled to, and laid out there, until it holds still.
  /// Returns false when the text has no such character.
  @discardableResult private func showLine(at offset: Int, below: CGFloat) -> Bool {
    guard let layout = textView.textLayoutManager, let content = textView.textContentStorage,
          let location = content.location(content.documentRange.location, offsetBy: offset) else { return false }

    for _ in 0..<8 {
      var lineTop: CGFloat?
      layout.enumerateTextLayoutFragments(from: location, options: .ensuresLayout) { fragment in
        let within = offset - content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        let line = fragment.textLineFragments.last { $0.characterRange.location <= within }
        lineTop = fragment.layoutFragmentFrame.minY + (line?.typographicBounds.minY ?? 0)
        return false
      }
      guard let lineTop else { return false }

      let proposed = NSRect(x: clip.bounds.minX, y: lineTop + below + textView.textContainerOrigin.y - contentInsets.top, width: clip.bounds.width, height: clip.bounds.height)
      let origin = clip.constrainBoundsRect(proposed).minY
      guard abs(clip.bounds.minY - origin) > 0.5 else { break }

      scrollClip(to: origin)
      layout.textViewportLayoutController.layoutViewport()
    }

    return true
  }

  private func scrollToBottom() {
    guard abs(clip.bounds.minY - clip.bottomOrigin) > 0.5 else { return }

    scrollClip(to: clip.bottomOrigin)
    layoutViewportLater()
  }

  private func scrollClip(to originY: CGFloat) {
    placing {
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: originY))
      reflectScrolledClipView(clip)
    }
  }

  /// TextKit 2 grows an estimated document as the end comes into view, after the viewport was laid out for the shorter one,
  /// which leaves the last paragraphs undrawn until the next scroll.
  /// Scrolls run from frame and clip notifications that AppKit posts inside the text view's setFrameSize, which holds the old
  /// viewport range unretained and scrolls to it afterward, so laying out the viewport there frees that range: lay it out after.
  /// Laying the end out can move it again, and text shorter than the view posts no resize to follow it by.
  private func layoutViewportLater() {
    Task { [weak self] in
      guard let self else { return }

      if isPinned { return followBottom() }

      textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }
  }

  /// A split view takes the view out of the window to rearrange it, which moves the clip with no reader scrolling.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    if window != nil, isPinned { scrollToBottom() }
  }

  /// A resize of the clip keeps the pin, as does a move the view makes itself or any move while out of the window; any other
  /// move of the clip is the reader scrolling, which sets it. The text view's resizes run inside `placing`, so a change in its
  /// height is not read here: TextKit 2 changes it on most scrolls through text it had only estimated.
  /// A move up always leaves the end, however short, or text growing under a slow scroll would pull it back each time.
  @objc private func clipChanged() {
    let movedUp = clip.bounds.minY < clipTop - 0.5
    clipTop = clip.bounds.minY

    if clip.bounds.size != clipSize {
      clipSize = clip.bounds.size

      if isPinned { scrollToBottom() }

      // A taller view can uncover the end of the turns loaded, where no scroll can move it to ask for more.
      if isNearTop || hasLaterTurns && isNearBottom { onApproachEdge() }
    } else if !isPlacing, window != nil {
      isPinned = !hasLaterTurns && clip.isAtBottom && !movedUp

      if !isPinned && isNearTop || hasLaterTurns && isNearBottom { onApproachEdge() }
    }

    showJumpButton()
  }
}

/// A short document rests against the clip's bottom.
private final class TranscriptClipView: NSClipView {
  /// The end of the text, including its insets. The document frame fills the clip even when the text is shorter.
  private var documentBottom: CGFloat? {
    guard let textView = documentView as? TranscriptTextView else { return nil }
    guard let layout = textView.textLayoutManager else { return textView.frame.maxY + contentInsets.bottom }

    // The last paragraph's frame, since the layout's usage bounds can keep the height of text a closed row took with it.
    var lastParagraphEnd = 0.0
    layout.enumerateTextLayoutFragments(from: layout.documentRange.endLocation, options: .reverse) { fragment in
      lastParagraphEnd = fragment.layoutFragmentFrame.maxY
      return false
    }

    let textEnd = textView.frame.minY + textView.textContainerOrigin.y + lastParagraphEnd + textView.textContainerInset.height
    return min(textView.frame.maxY, textEnd) + contentInsets.bottom
  }

  var bottomOrigin: CGFloat { (documentBottom ?? bounds.maxY) - bounds.height }
  var isAtBottom: Bool { bounds.minY >= bottomOrigin - 4 }

  override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
    var rect = super.constrainBoundsRect(proposedBounds)
    guard let documentBottom else { return rect }

    let bottom = documentBottom - rect.height
    rect.origin.y = min(max(proposedBounds.minY, min(-contentInsets.top, bottom)), bottom)
    return rect
  }
}
