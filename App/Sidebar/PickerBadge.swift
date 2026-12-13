import AppKit

/// An outlined count over a sidebar picker button's symbol, such as the uncommitted files on the folder. Hidden at zero.
final class PickerBadge: NSView {
  private static let font: NSFont = {
    let condensed = NSFont.systemFont(ofSize: 10, weight: .semibold, width: .condensed)
    let digits = condensed.fontDescriptor.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, .selectorIdentifier: kMonospacedNumbersSelector]]])
    return NSFont(descriptor: digits, size: 10) ?? condensed
  }()

  var count = 0 { didSet { isHidden = count == 0; invalidateIntrinsicContentSize(); face.needsDisplay = true } }
  var selected = false { didSet { face.needsDisplay = true } }
  private var label: String { count > 99 ? "99+" : String(count) }
  // The accessory bar bezel draws an unselected button's symbol at about 55% opacity, so the badge dims the same to match the folder.
  private var color: NSColor { selected ? .controlAccentColor : .secondaryLabelColor.withAlphaComponent(0.55) }
  private var text: NSAttributedString { NSAttributedString(string: label, attributes: [.font: Self.font, .foregroundColor: color]) }

  // The fill is the sidebar's own material, so the badge hides the folder under it without a brighter patch.
  private let fill = NSVisualEffectView()
  private lazy var face = Face(badge: self)

  override init(frame: NSRect) {
    super.init(frame: frame)
    fill.material = .sidebar
    fill.blendingMode = .behindWindow
    fill.state = .followsWindowActiveState

    for view in [fill, face] as [NSView] {
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      addSubview(view)
    }
  }

  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: max(14, ceil(text.size().width) + 7), height: 14) }

  override func layout() {
    super.layout()
    fill.maskImage = NSImage(size: bounds.size, flipped: false) { rect in
      NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
      return true
    }
  }

  /// Clicks go to the button under it.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func isAccessibilityElement() -> Bool { false }

  private final class Face: NSView {
    unowned let badge: PickerBadge

    init(badge: PickerBadge) { self.badge = badge; super.init(frame: .zero) }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
      let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
      badge.color.setStroke()
      outline.stroke()
      let text = badge.text
      let size = text.size()
      text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}
