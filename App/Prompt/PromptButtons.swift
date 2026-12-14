import AppKit

/// A round symbol button for the prompt's row. Its circle darkens on hover and press; a `filled` button shows it at rest too.
final class PromptCircleButton: NSButton {
  static let diameter = 28.0
  private let filled: Bool
  private var isHovered = false {
    didSet { if isHovered != oldValue { needsDisplay = true } }
  }

  init(filled: Bool = false) {
    self.filled = filled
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
    var fill: NSColor? = filled ? .quaternarySystemFill : nil

    if !isEnabled {
      fill = filled ? .quinarySystemFill : nil
    } else if isHighlighted {
      fill = .secondarySystemFill
    } else if isHovered {
      fill = .tertiarySystemFill
    }

    if let fill {
      fill.setFill()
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
      NSColor.tertiarySystemFill.setFill()
      NSBezierPath(ovalIn: bounds).fill()
    }

    super.draw(dirtyRect)
  }
}
