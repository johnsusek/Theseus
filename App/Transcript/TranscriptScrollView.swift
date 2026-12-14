import AppKit
import QuartzCore

/// Manages the transcript's position while the text grows and the reader scrolls.
final class TranscriptScrollView: NSScrollView {
  struct Position {
    let origin: NSPoint
    let isPinned: Bool
  }

  private let textView: TranscriptTextView
  private let clip = TranscriptClipView()
  private(set) var isPinned = true {
    didSet { clip.holdsPlace = isPinned }
  }
  private var isScrollingToBottom = false
  private var glide: CADisplayLink?
  private var glideTime: CFTimeInterval = 0
  /// A move above the last origin while gliding means the reader scrolled up.
  private var glideOrigin: CGFloat = 0
  private var clipSize = NSSize.zero
  var onDocumentResize: () -> Void = {}

  init(textView: TranscriptTextView) {
    self.textView = textView
    super.init(frame: .zero)
    contentView = clip
    documentView = textView
    drawsBackground = false
    hasVerticalScroller = true
    automaticallyAdjustsContentInsets = false
    autoresizingMask = [.width, .height]
    clip.postsBoundsChangedNotifications = true

    NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.boundsDidChangeNotification, object: clip)
    NotificationCenter.default.addObserver(self, selector: #selector(documentResized), name: NSView.frameDidChangeNotification, object: textView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TranscriptScrollView is built in code") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    if window == nil { endGlide() }
  }

  // Closing Find leaves a caret in place of the selected match.
  override var isFindBarVisible: Bool {
    didSet {
      guard oldValue, !isFindBarVisible else { return }

      textView.setSelectedRange(NSRange(location: textView.selectedRange().location, length: 0))
    }
  }

  func setBottomInset(_ inset: CGFloat) {
    contentInsets.bottom = inset

    if isPinned { scrollToBottom() }
  }

  func suspendPosition() -> Position {
    endGlide()
    return Position(origin: clip.bounds.origin, isPinned: isPinned)
  }

  func restorePosition(_ position: Position) {
    isPinned = position.isPinned

    if isPinned {
      scrollToBottom()
    } else {
      clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: position.origin, size: clip.bounds.size)).origin)
      reflectScrolledClipView(clip)
    }
  }

  /// A click that changes the text holds the row in place after any current glide lands.
  func beginPreservingPosition() {
    if glide != nil {
      endGlide()
      scrollToBottom()
    }

    isPinned = false
  }

  func endPreservingPosition() {
    isPinned = clip.isAtBottom
  }

  func contentChanged(wasEmpty: Bool) {
    guard isPinned else { return }

    if wasEmpty {
      scrollToBottom()
    } else {
      follow()
    }
  }

  func followBottom() {
    isPinned = true
    scrollToBottom()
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

    if isPinned { follow() }
  }

  private func scrollToBottom() {
    guard abs(clip.bounds.minY - clip.bottomOrigin) > 0.5 else { return }

    scrollClip(to: clip.bottomOrigin)
    layoutViewportLater()
  }

  private func scrollClip(to originY: CGFloat) {
    isScrollingToBottom = true
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: originY))
    reflectScrolledClipView(clip)
    isScrollingToBottom = false
  }

  /// TextKit 2 grows an estimated document as the end comes into view, after the viewport was laid out for the shorter one,
  /// which leaves the last paragraphs undrawn until the next scroll.
  /// Scrolls run from frame and clip notifications that AppKit posts inside the text view's setFrameSize, which holds the old
  /// viewport range unretained and scrolls to it afterward, so laying out the viewport there frees that range: lay it out after.
  private func layoutViewportLater() {
    Task { [weak self] in self?.textView.textLayoutManager?.textViewportLayoutController.layoutViewport() }
  }

  /// Glides the pinned view down to text added at the end. A long way, such as a session just shown, jumps.
  private func follow() {
    guard window != nil, !inLiveResize, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, clip.bottomOrigin - clip.bounds.minY < clip.bounds.height else {
      endGlide()
      return scrollToBottom()
    }

    guard glide == nil else { return }

    glideTime = CACurrentMediaTime()
    glideOrigin = clip.bounds.minY
    glide = displayLink(target: self, selector: #selector(glideStep))
    glide?.add(to: .main, forMode: .common)
  }

  /// Each frame covers part of the way left to the bottom, which keeps moving while text arrives, so the text slides up rather than stepping a line at a time.
  @objc private func glideStep(_ link: CADisplayLink) {
    guard isPinned else { return endGlide() }

    let elapsed = link.timestamp - glideTime
    let remaining = clip.bottomOrigin - clip.bounds.minY
    glideTime = link.timestamp

    if abs(remaining) > 0.5 {
      let step = remaining < 0 ? remaining : remaining * (1 - exp(-elapsed / Self.glidePace))
      glideOrigin = abs(remaining - step) < 0.5 ? clip.bottomOrigin : clip.bounds.minY + step
      scrollClip(to: glideOrigin)
    }

    if abs(clip.bottomOrigin - clip.bounds.minY) <= 0.5 { endGlide() }
  }

  private func endGlide() {
    guard let glide else { return }

    glide.invalidate()
    self.glide = nil
    layoutViewportLater()
  }

  /// Seconds for the glide to cover about two thirds of the way left.
  private static let glidePace = 0.12

  /// A resize keeps the pin; any other move of the clip is a scroll, which sets it.
  /// While gliding the view is short of the bottom on purpose, so only a move up lets go.
  @objc private func clipChanged() {
    if clip.bounds.size != clipSize {
      clipSize = clip.bounds.size

      if isPinned { scrollToBottom() }
    } else if !isScrollingToBottom {
      isPinned = glide == nil ? clip.isAtBottom : clip.bounds.minY >= glideOrigin - 1
    }
  }
}

/// A short document rests against the clip's bottom. While following new text, the clip can hold its place during a glide.
private final class TranscriptClipView: NSClipView {
  var holdsPlace = true

  /// The end of the text, including its insets. The document frame fills the clip even when the text is shorter.
  private var documentBottom: CGFloat? {
    guard let textView = documentView as? TranscriptTextView else { return nil }
    guard let layout = textView.textLayoutManager else { return textView.frame.maxY + contentInsets.bottom }

    let textEnd = textView.frame.minY + textView.textContainerOrigin.y + layout.usageBoundsForTextContainer.maxY + textView.textContainerInset.height
    return min(textView.frame.maxY, textEnd) + contentInsets.bottom
  }

  var bottomOrigin: CGFloat { (documentBottom ?? bounds.maxY) - bounds.height }
  var isAtBottom: Bool { bounds.minY >= bottomOrigin - 4 }

  override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
    var rect = super.constrainBoundsRect(proposedBounds)
    guard let documentBottom else { return rect }

    let bottom = documentBottom - rect.height
    let top = min(-contentInsets.top, bottom, holdsPlace ? bounds.minY : .infinity)
    rect.origin.y = min(max(proposedBounds.minY, top), bottom)
    return rect
  }
}
