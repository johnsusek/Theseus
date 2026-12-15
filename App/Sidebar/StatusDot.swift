import AppKit

/// A list row's status dot, the same size in every list; another symbol, such as a failure's cross, shows at its own size.
final class StatusDot: NSImageView {
  private var pulses = false

  init() {
    super.init(frame: .zero)
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("StatusDot is built in code") }

  /// Shows the symbol in `color`, or hides it when `color` is nil. A pulsing dot fades in and out.
  func show(_ color: NSColor?, label: String?, symbol: String = "circle.fill", pulses: Bool = false) {
    isHidden = color == nil
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
    symbolConfiguration = symbol == "circle.fill" ? NSImage.SymbolConfiguration(pointSize: statusDotSize, weight: .regular) : nil
    contentTintColor = color
    toolTip = label
    setAccessibilityLabel(label)
    let pulsing = pulses && color != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    guard pulsing != self.pulses else { return }

    self.pulses = pulsing
    if pulsing {
      addSymbolEffect(.pulse, options: .repeating)
    } else {
      removeAllSymbolEffects()
    }
  }
}
