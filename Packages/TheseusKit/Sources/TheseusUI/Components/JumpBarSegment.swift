import AppKit

/// One segment of a `JumpBar`, as in Xcode: an icon, a name and an indicator, on a rounded fill while the pointer is over it. The
/// indicator is a chevron toward the next segment at rest and pop-up arrows while hovered or open. A click opens a menu of the
/// items `fill` gives, with the shown one over the segment.
package final class JumpBarSegment: NSControl {
  var fill: () -> (items: [NSMenuItem], shown: NSMenuItem?) = { ([], nil) }
  private let choices = NSMenu()
  private let icon = NSImageView()
  private let name = NSTextField(labelWithString: "")
  private let indicator = NSImageView()
  private var isLast = false
  private var isHovered = false
  private var isOpen = false

  private static let chevron = NSImage(systemSymbolName: "chevron.compact.right", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
  private static let arrows = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .medium))

  /// `compressionResistance` sets how readily the name truncates when the bar runs out of room.
  init(compressionResistance: NSLayoutConstraint.Priority) {
    super.init(frame: .zero)
    name.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
    name.lineBreakMode = .byTruncatingTail
    name.setContentCompressionResistancePriority(compressionResistance, for: .horizontal)
    indicator.contentTintColor = .labelColor

    // With the label's own inset and the icon's margin, these put the ink where Xcode's jump bar has it.
    let row = NSStackView(views: [icon, name, indicator])
    row.spacing = 4.5
    row.setCustomSpacing(4, after: name)
    row.edgeInsets = NSEdgeInsets(top: 0, left: 3, bottom: 0, right: 3)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)

    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 20),
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 14),
      icon.heightAnchor.constraint(equalToConstant: 14),
      // Wide enough for either symbol, so hovering never moves the segments after this one.
      indicator.widthAnchor.constraint(equalToConstant: 8)
    ])
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("JumpBarSegment is built in code") }

  func show(_ item: NSMenuItem, isLast: Bool) {
    name.stringValue = item.title
    icon.image = item.image
    icon.isHidden = item.image == nil
    self.isLast = isLast
    update()
  }

  private func update() {
    let active = isHovered || isOpen
    indicator.image = active ? Self.arrows : isLast ? nil : Self.chevron
    needsDisplay = true
  }

  override package func draw(_ dirtyRect: NSRect) {
    guard isHovered || isOpen else { return }

    NSColor.tertiarySystemFill.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
  }

  /// The icon and name are parts of this one control, for clicks and tooltips alike.
  override package func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

  override package func mouseEntered(with event: NSEvent) {
    isHovered = true
    update()
  }

  override package func mouseExited(with event: NSEvent) {
    isHovered = false
    update()
  }

  /// Opens on mouse-down, as a pop-up button does, so a drag that starts here can pick an item.
  override package func mouseDown(with event: NSEvent) { open() }

  override package func performClick(_ sender: Any?) { open() }

  override package var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }

  override package func keyDown(with event: NSEvent) {
    guard event.charactersIgnoringModifiers == " " else { return super.keyDown(with: event) }

    open()
  }

  override package var focusRingMaskBounds: NSRect { bounds }
  override package func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill() }

  private func open() {
    let (items, shown) = fill()
    choices.items = items
    isOpen = true
    update()
    choices.popUp(positioning: shown, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    isOpen = false
    isHovered = bounds.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
    update()
  }

  override package func isAccessibilityElement() -> Bool { true }
  override package func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
  override package func accessibilityLabel() -> String? { name.stringValue }

  override package func accessibilityPerformPress() -> Bool {
    open()
    return true
  }
}
