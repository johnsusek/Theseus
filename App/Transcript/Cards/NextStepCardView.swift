import AppKit

/// The last turn's recap from the model's `wrap_up` call, with its question, where each button sends its title as the reply,
/// and a close button that folds the card into a question row.
/// The buttons have no key equivalents, since Return belongs to the prompt field, so none is drawn as the default.
final class NextStepCardView: NSView, CardContent {
  private static let padding = 14.0
  private static let spacing = 10.0
  private let recap: NSTextField
  private let ask: NSTextField?
  /// The recommended answer first.
  private let buttons: [CapsuleButton]
  private let closeButton = NSButton()
  private let reply: (String) -> Void
  private let close: () -> Void

  /// Off while another process has the session open.
  var canReply: Bool {
    didSet { updateButtons() }
  }

  override var isFlipped: Bool { true }

  /// The text stops short of the close button.
  private var textWidth: CGFloat { bounds.width - Self.padding * 2 - 24 }

  init(step: NextStep, canReply: Bool, reply: @escaping (String) -> Void, close: @escaping () -> Void) {
    recap = NSTextField(wrappingLabelWithString: step.recap)
    ask = step.ask.map { NSTextField(wrappingLabelWithString: $0) }
    buttons = step.ask != nil ? step.actions.map(CapsuleButton.init) : []
    self.reply = reply
    self.close = close
    self.canReply = canReply
    super.init(frame: .zero)

    recap.font = NSFont.systemFont(ofSize: 13)
    recap.textColor = .secondaryLabelColor
    recap.isSelectable = true
    ask?.font = NSFont.systemFont(ofSize: 13)
    ask?.isSelectable = true
    closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: .cardClose))?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
    closeButton.isBordered = false
    closeButton.contentTintColor = .secondaryLabelColor
    closeButton.target = self
    closeButton.action = #selector(closed)

    for button in buttons {
      button.target = self
      button.action = #selector(pressed(_:))
    }

    updateButtons()

    for view in [recap, ask, closeButton].compactMap({ $0 }) + buttons { addSubview(view) }

    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(String(localized: .cardNextStep))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("NextStepCardView is built in code") }

  private func updateButtons() {
    for button in buttons { button.isEnabled = canReply }
  }

  @objc private func pressed(_ sender: NSButton) { reply(sender.title) }

  @objc private func closed() { close() }

  private func textHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
    ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0)
  }

  func height(for width: CGFloat) -> CGFloat {
    let inner = width - Self.padding * 2 - 24
    var height = Self.padding + textHeight(recap, width: inner) + Self.padding

    if let ask { height += Self.spacing + textHeight(ask, width: inner) }

    if let button = buttons.first { height += Self.spacing + button.fittingSize.height }

    return height
  }

  override func layout() {
    super.layout()
    var top = Self.padding

    recap.frame = NSRect(x: Self.padding, y: top, width: textWidth, height: textHeight(recap, width: textWidth))
    top = recap.frame.maxY + Self.spacing
    closeButton.frame = NSRect(x: bounds.width - Self.padding - 16, y: Self.padding, width: 16, height: 16)

    if let ask {
      ask.frame = NSRect(x: Self.padding, y: top, width: textWidth, height: textHeight(ask, width: textWidth))
      top = ask.frame.maxY + Self.spacing
    }

    var left = Self.padding

    for button in buttons {
      let size = button.fittingSize
      button.frame = NSRect(origin: NSPoint(x: left, y: top), size: size)
      left += size.width + 8
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
    NSColor.separatorColor.setStroke()
    border.stroke()
  }
}

/// An outlined capsule with its title in the text color: a reply that reads as a choice, not as the default button Return would press.
final class CapsuleButton: NSButton {
  private static let font = NSFont.systemFont(ofSize: 13)

  init(title: String) {
    super.init(frame: .zero)
    self.title = title
    isBordered = false
    setButtonType(.momentaryChange)
    retitle()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("CapsuleButton is built in code") }

  override var intrinsicContentSize: NSSize { NSSize(width: ceil(attributedTitle.size().width) + 28, height: 26) }

  override var fittingSize: NSSize { intrinsicContentSize }

  override var isHighlighted: Bool {
    didSet { needsDisplay = true }
  }

  override var isEnabled: Bool {
    didSet { retitle() }
  }

  /// A borderless button draws its title in the accent color when it is pressed, and fades it when disabled, so the title sets its own color.
  private func retitle() {
    attributedTitle = NSAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: isEnabled ? NSColor.labelColor : NSColor.tertiaryLabelColor])
    attributedAlternateTitle = attributedTitle
  }

  override func draw(_ dirtyRect: NSRect) {
    let capsule = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: (bounds.height - 1) / 2, yRadius: (bounds.height - 1) / 2)

    if isHighlighted {
      NSColor.quaternarySystemFill.setFill()
      capsule.fill()
    }

    NSColor.separatorColor.setStroke()
    capsule.stroke()
    super.draw(dirtyRect)
  }
}
