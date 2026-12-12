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

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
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

/// A pull-down drawn as plain text. Hovering or opening it shows a capsule and an up-down chevron; the chevron's room is kept at
/// rest so neighbors do not shift. Its frame reaches `overhang` past its alignment rect on each side, so neighboring pickers overlap
/// inside their padding; only one capsule shows at a time.
final class PromptPicker: NSControl {
  static let height = 24.0
  static let overhang = 3.0
  private static let inset = 9.0
  private static let chevronGap = 0.0
  private static let chevron = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
  let pickerMenu = NSMenu()
  var title = "" {
    didSet { if title != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } }
  }
  var titleColor = NSColor.labelColor {
    didSet { needsDisplay = true }
  }
  /// Fades the title while a turn runs; the picker still opens.
  var dims = false {
    didSet { if dims != oldValue { needsDisplay = true } }
  }
  private var isHovered = false {
    didSet { if isHovered != oldValue { needsDisplay = true } }
  }
  private var isOpen = false {
    didSet { needsDisplay = true }
  }

  private let titleFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
  private var chevronWidth: Double { Double(Self.chevron?.size.width ?? 0) }

  override init(frame: NSRect) {
    super.init(frame: frame)
    pickerMenu.autoenablesItems = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PromptPicker is built in code") }

  override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: Self.overhang, bottom: 0, right: Self.overhang) }

  /// The part of the frame a neighbor does not overlap, which alone takes hovers and clicks.
  private var ownRect: NSRect { bounds.insetBy(dx: Self.overhang, dy: 0) }

  override func hitTest(_ point: NSPoint) -> NSView? {
    ownRect.contains(convert(point, from: superview)) ? super.hitTest(point) : nil
  }

  override var intrinsicContentSize: NSSize {
    let text = ceil((title as NSString).size(withAttributes: [.font: titleFont]).width)
    return NSSize(width: Self.inset * 2 + text + Self.chevronGap + chevronWidth, height: Self.height)
  }

  override var isEnabled: Bool {
    didSet { needsDisplay = true }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: ownRect, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
  }

  override func mouseEntered(with event: NSEvent) { isHovered = true }

  override func mouseExited(with event: NSEvent) { isHovered = false }

  override func mouseDown(with event: NSEvent) { open() }

  private func open() {
    guard isEnabled else { return }

    isOpen = true
    pickerMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : -4), in: self)
    isOpen = false
    isHovered = window.map { ownRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
  }

  override func draw(_ dirtyRect: NSRect) {
    let shows = isEnabled && (isHovered || isOpen)

    if shows {
      NSColor.labelColor.withAlphaComponent(isOpen ? 0.16 : 0.1).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    let color = isEnabled && !dims ? titleColor : titleColor.withAlphaComponent(0.5)
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let text = NSAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: color, .paragraphStyle: style])
    let textWidth = max(0, bounds.width - Self.inset * 2 - Self.chevronGap - chevronWidth)
    let textHeight = ceil(text.size().height)
    text.draw(with: NSRect(x: Self.inset, y: (bounds.height - textHeight) / 2, width: textWidth, height: textHeight), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

    guard shows, let chevron = Self.chevron else { return }

    let size = chevron.size
    let tinted = NSImage(size: size, flipped: false) { rect in
      chevron.draw(in: rect)
      color.set()
      rect.fill(using: .sourceAtop)
      return true
    }
    tinted.draw(in: NSRect(x: Self.inset + textWidth + Self.chevronGap, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
  }

  override func isAccessibilityElement() -> Bool { true }

  override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }

  override func accessibilityValue() -> Any? { title }

  override func accessibilityPerformPress() -> Bool {
    open()
    return true
  }
}
