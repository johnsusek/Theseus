import AppKit
import QuartzCore

/// Manages the transcript's position while the text grows and the reader scrolls.
final class TranscriptScrollView: NSScrollView {
  /// The reader's place: following the end, or at a line, named by its first character, with the view's top `below` that line's.
  enum Position {
    case end
    case line(offset: Int, below: CGFloat)
  }

  private let textView: TranscriptTextView
  private let clip = TranscriptClipView()
  private(set) var isPinned = true {
    didSet {
      clip.holdsPlace = isPinned
      showJumpButton()
    }
  }
  /// Floats over the bottom right corner while the reader is scrolled up, as in Xcode's console.
  private let jumpButton = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: String(localized: .transcriptScrollToBottom)) ?? NSImage(), target: nil, action: nil)
  /// While the view scrolls itself to the end or to a kept place, which is not the reader scrolling.
  private var isPlacing = false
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
    tile()

    if isPinned { scrollToBottom() }
  }

  func suspendPosition() -> Position {
    endGlide()
    guard !isPinned, let layout = textView.textLayoutManager, let content = textView.textContentStorage,
          let start = layout.textViewportLayoutController.viewportRange?.location, let fragment = layout.textLayoutFragment(for: start) else { return .end }

    let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
    return .line(offset: offset, below: clip.bounds.minY - textView.textContainerOrigin.y - fragment.layoutFragmentFrame.minY)
  }

  /// TextKit 2 only estimates where text it has not laid out sits and how tall the document is, so a place kept as a distance from
  /// the top comes back wrong. The line is found by its character and scrolled to, and laid out there, until it holds still.
  func restorePosition(_ position: Position) {
    guard case .line(let offset, let below) = position, let layout = textView.textLayoutManager, let content = textView.textContentStorage,
          let location = content.location(content.documentRange.location, offsetBy: offset) else { return followBottom() }

    endGlide()
    isPinned = false

    for _ in 0..<8 {
      var top: CGFloat?
      layout.enumerateTextLayoutFragments(from: location, options: .ensuresLayout) { fragment in
        top = fragment.layoutFragmentFrame.minY
        return false
      }
      guard let top else { return followBottom() }

      let origin = clip.constrainBoundsRect(NSRect(x: clip.bounds.minX, y: top + textView.textContainerOrigin.y + below, width: clip.bounds.width, height: clip.bounds.height)).minY
      guard abs(clip.bounds.minY - origin) > 0.5 else { break }

      scrollClip(to: origin)
      layout.textViewportLayoutController.layoutViewport()
    }

    isPinned = clip.isAtBottom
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
      followBottom()
    } else {
      follow()
    }
  }

  /// TextKit 2 estimates the height of text it has not laid out, so the end moves down once the last screen is laid out.
  /// Scroll and lay out again until the end holds still.
  func followBottom() {
    isPinned = true
    endGlide()

    for _ in 0..<8 {
      guard abs(clip.bounds.minY - clip.bottomOrigin) > 0.5 else { return }

      scrollClip(to: clip.bottomOrigin)
      textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
    }
  }

  @objc private func jumpToBottom(_ sender: Any?) { followBottom() }

  /// Shown only while more than a few lines sit below the view.
  private func showJumpButton() {
    let hidden = isPinned || clip.bottomOrigin - clip.bounds.minY < 60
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

    if isPinned { follow() }
  }

  private func scrollToBottom() {
    guard abs(clip.bounds.minY - clip.bottomOrigin) > 0.5 else { return }

    scrollClip(to: clip.bottomOrigin)
    layoutViewportLater()
  }

  private func scrollClip(to originY: CGFloat) {
    isPlacing = true
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: originY))
    reflectScrolledClipView(clip)
    isPlacing = false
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
    } else if !isPlacing {
      isPinned = glide == nil ? clip.isAtBottom : clip.bounds.minY >= glideOrigin - 1
    }

    showJumpButton()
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
