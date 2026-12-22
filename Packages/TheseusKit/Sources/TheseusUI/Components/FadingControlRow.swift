import AppKit

/// Controls on one line that never wraps: what passes the trailing edge is cut off, and the edge fades out over its last points
/// rather than cutting a control hard.
package final class FadingControlRow: NSView {
  private static let fade = 24.0
  /// How far the mask reaches past the row on every side but the trailing one, since a button draws its bezel outside its frame.
  private static let outset = 10.0
  private let stack = NSStackView()
  private let fadeMask = CAGradientLayer()

  package var views: [NSView] = [] {
    didSet {
      stack.setViews(views, in: .leading)
      needsLayout = true
    }
  }

  override package init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    stack.orientation = .horizontal
    stack.spacing = 6
    addSubview(stack)
    fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
    fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    fadeMask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("FadingControlRow is built in code") }

  override package func layout() {
    super.layout()

    let content = stack.fittingSize
    stack.frame = NSRect(x: 0, y: (bounds.height - content.height) / 2, width: content.width, height: content.height)

    guard content.width > bounds.width else {
      layer?.mask = nil
      return
    }

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fadeMask.frame = NSRect(x: -Self.outset, y: -Self.outset, width: bounds.width + Self.outset, height: bounds.height + 2 * Self.outset)
    fadeMask.locations = [0, NSNumber(value: 1 - Self.fade / fadeMask.frame.width), 1]
    CATransaction.commit()
    layer?.mask = fadeMask
  }
}
