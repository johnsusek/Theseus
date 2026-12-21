import AppKit

/// A card in the transcript: a rounded frame whose content is laid out top down, read by VoiceOver as one group.
class CardView: RoundedFrame {
  /// The space between a card's parts.
  static let spacing = 10.0

  override var isFlipped: Bool { true }

  init(label: String, tint: NSColor? = nil) {
    super.init(corner: .card, tint: tint)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(label)
  }

  required init?(coder: NSCoder) { nil }
}
