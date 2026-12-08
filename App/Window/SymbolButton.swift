import AppKit

/// A borderless symbol-only button that takes clicks across at least a 24 by 22 point rect around its symbol, so the pointer does
/// not have to land on the symbol's own pixels.
class SymbolButton: NSButton {
  static let minimumSize = NSSize(width: 24, height: 22)

  override var intrinsicContentSize: NSSize {
    let size = super.intrinsicContentSize
    return NSSize(width: max(size.width, Self.minimumSize.width), height: max(size.height, Self.minimumSize.height))
  }

  override var fittingSize: NSSize { intrinsicContentSize }

  convenience init(symbol: String, label: String, target: AnyObject?, action: Selector?) {
    self.init(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: target, action: action)
    isBordered = false
    imagePosition = .imageOnly
    toolTip = label
  }
}
