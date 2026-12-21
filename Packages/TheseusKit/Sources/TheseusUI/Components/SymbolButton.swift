import AppKit

/// A symbol-only button that is clear at rest and draws the accessory bar bezel on hover, press and keyboard focus. It takes clicks
/// across at least a 24 by 22 point rect around its symbol, so the pointer does not have to land on the symbol's own pixels.
package class SymbolButton: NSButton {
  static let minimumSize = NSSize(width: 24, height: 22)

  override package init(frame: NSRect) {
    super.init(frame: frame)
    bezelStyle = .accessoryBarAction
    showsBorderOnlyWhileMouseInside = true
    imagePosition = .imageOnly
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SymbolButton is built in code") }

  override package var intrinsicContentSize: NSSize {
    let size = super.intrinsicContentSize
    return NSSize(width: max(size.width, Self.minimumSize.width), height: max(size.height, Self.minimumSize.height))
  }

  override package var fittingSize: NSSize { intrinsicContentSize }

  package convenience init(symbol: String, label: String, target: AnyObject?, action: Selector?) {
    self.init(frame: .zero)
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
    self.target = target
    self.action = action
    toolTip = label
  }
}
