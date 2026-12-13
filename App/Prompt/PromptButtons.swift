import AppKit

/// A round symbol button for the prompt's row. Its circle darkens on hover and press; `restFill` is the circle's opacity at rest,
/// zero for a bare symbol.
final class PromptCircleButton: NSButton {
  static let diameter = 28.0
  var restFill = 0.0
  private var isHovered = false {
    didSet { if isHovered != oldValue { needsDisplay = true } }
  }

  init(restFill: Double) {
    self.restFill = restFill
    super.init(frame: .zero)
    isBordered = false
    imagePosition = .imageOnly
    (cell as? NSButtonCell)?.highlightsBy = []
  }

  /// Without this the frame grows past the 28 point alignment rect and the circle stretches.
  override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptCircleButton is built in code") }

  override var intrinsicContentSize: NSSize { NSSize(width: Self.diameter, height: Self.diameter) }

  override var isEnabled: Bool {
    didSet { needsDisplay = true }
  }

  private lazy var hoverArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if !trackingAreas.contains(hoverArea) { addTrackingArea(hoverArea) }
  }

  override func mouseEntered(with event: NSEvent) { isHovered = true }

  override func mouseExited(with event: NSEvent) { isHovered = false }

  override func draw(_ dirtyRect: NSRect) {
    var fill = restFill

    if !isEnabled {
      fill /= 2
    } else if isHighlighted {
      fill = max(fill, 0.1) + 0.16
    } else if isHovered {
      fill = max(fill, 0.1) + 0.08
    }

    if fill > 0 {
      NSColor.labelColor.withAlphaComponent(fill).setFill()
      NSBezierPath(ovalIn: bounds).fill()
    }

    super.draw(dirtyRect)
  }
}

/// A symbol-only pull-down for the prompt's row whose circle shows on hover, matching `PromptCircleButton`.
final class PromptCirclePullDown: NSPopUpButton {
  private var isHovered = false {
    didSet { if isHovered != oldValue { needsDisplay = true } }
  }

  override var intrinsicContentSize: NSSize { NSSize(width: PromptCircleButton.diameter, height: PromptCircleButton.diameter) }

  override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

  private lazy var hoverArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if !trackingAreas.contains(hoverArea) { addTrackingArea(hoverArea) }
  }

  override func mouseEntered(with event: NSEvent) { isHovered = true }

  override func mouseExited(with event: NSEvent) { isHovered = false }

  override func draw(_ dirtyRect: NSRect) {
    if isHovered && isEnabled {
      NSColor.labelColor.withAlphaComponent(0.18).setFill()
      NSBezierPath(ovalIn: bounds).fill()
    }

    super.draw(dirtyRect)
  }
}
