import AppKit
import TheseusRenderer

/// The rounded outline shared by transcript cards and tiles, clipping its content to its corners. A card's outline is 1 pt; a
/// smaller shape's is a hairline. A tint washes the frame and colors its outline.
class RoundedFrame: NSView {
  private let tint: NSColor?

  init(corner: Decoration.Corner, tint: NSColor? = nil, frame: NSRect = .zero) {
    self.tint = tint
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = corner.rawValue
    layer?.borderWidth = corner == .card ? 1 : 0.5
    layer?.masksToBounds = true
  }

  required init?(coder: NSCoder) { nil }

  /// The text puts a card at a line's fractional y. A button cell snaps its glyph to the pixel grid but not its title, so the
  /// content moves onto the grid to keep each glyph on its title's line.
  override func layout() {
    let offset = backingAlignedRect(bounds, options: .alignAllEdgesNearest).minY - bounds.minY

    if bounds.minY != -offset { setBoundsOrigin(NSPoint(x: 0, y: -offset)) }

    super.layout()
  }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.borderColor = (tint?.withAlphaComponent(0.5) ?? .separatorColor).cgColor
    layer?.backgroundColor = tint?.withAlphaComponent(0.06).cgColor
  }
}
