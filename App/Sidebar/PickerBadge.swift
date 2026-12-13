import AppKit

/// An outlined count over a sidebar picker button's symbol, such as the uncommitted files on the folder. Hidden at zero.
final class PickerBadge: NSView {
  private static let font: NSFont = {
    let condensed = NSFont.systemFont(ofSize: 10, weight: .semibold, width: .condensed)
    let digits = condensed.fontDescriptor.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, .selectorIdentifier: kMonospacedNumbersSelector]]])
    return NSFont(descriptor: digits, size: 10) ?? condensed
  }()

  var count = 0 { didSet { isHidden = count == 0; invalidateIntrinsicContentSize(); needsDisplay = true } }
  var selected = false { didSet { needsDisplay = true } }
  private var label: String { count > 99 ? "99+" : String(count) }
  // The accessory bar bezel draws an unselected button's symbol at about 55% opacity, so the badge dims the same to match the folder.
  private var color: NSColor { selected ? .controlAccentColor : .secondaryLabelColor.withAlphaComponent(0.55) }
  private var text: NSAttributedString { NSAttributedString(string: label, attributes: [.font: Self.font, .foregroundColor: color]) }

  override var intrinsicContentSize: NSSize { NSSize(width: max(14, ceil(text.size().width) + 7), height: 14) }

  override func draw(_ dirtyRect: NSRect) {
    let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
    NSColor.windowBackgroundColor.setFill()
    outline.fill()
    color.setStroke()
    outline.stroke()
    let text = text
    let size = text.size()
    text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
  }

  /// Clicks go to the button under it.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func isAccessibilityElement() -> Bool { false }
}
