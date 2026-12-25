import AppKit

/// A section header outside a source list, drawn as the source list draws its group rows: the title in small semibold type, dimmed
/// while the window is not key, and at the trailing end a chevron that shows while the pointer is over the header and opens and
/// closes the section.
final class CollapsibleHeader: NSView {
  static let height = SidebarHeaderCell.height
  let title = NSTextField(labelWithString: "")
  /// Called with the section's new open state when the chevron is clicked.
  var onToggle: (Bool) -> Void = { _ in }
  var isOpen = true {
    didSet { showChevron() }
  }
  private let chevron = NSButton()
  private var isHovered = false
  private static let symbol = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
  private static let openImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(symbol)
  private static let closedImage = NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: nil)?.withSymbolConfiguration(symbol)

  /// `leading` is the title's inset, to line up with the rows under it.
  init(leading: CGFloat) {
    super.init(frame: .zero)
    title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    title.lineBreakMode = .byTruncatingTail
    title.translatesAutoresizingMaskIntoConstraints = false
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    chevron.isBordered = false
    chevron.imagePosition = .imageOnly
    chevron.contentTintColor = .secondaryLabelColor
    chevron.target = self
    chevron.action = #selector(toggle(_:))
    chevron.translatesAutoresizingMaskIntoConstraints = false
    addSubview(title)
    addSubview(chevron)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: Self.height),
      title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leading),
      title.centerYAnchor.constraint(equalTo: centerYAnchor),
      chevron.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 4),
      chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
      chevron.widthAnchor.constraint(equalToConstant: 15)
    ])
    showChevron()
    showKeyState()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("CollapsibleHeader is built in code") }

  /// The chevron's accessibility label, the section's title.
  func show(title text: String) {
    title.stringValue = text
    chevron.setAccessibilityLabel(text)
  }

  @objc private func toggle(_ sender: NSButton) {
    isOpen.toggle()
    onToggle(isOpen)
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    showChevron()
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    showChevron()
  }

  /// A hidden chevron stays in the accessibility tree, as the source list's does.
  private func showChevron() {
    chevron.image = isOpen ? Self.openImage : Self.closedImage
    chevron.alphaValue = isHovered ? 1 : 0
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    NotificationCenter.default.removeObserver(self)
    guard let newWindow else { return }

    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(windowKeyChanged(_:)), name: name, object: newWindow)
    }
  }

  override func viewDidMoveToWindow() { showKeyState() }

  @objc private func windowKeyChanged(_ notification: Notification) { showKeyState() }

  private func showKeyState() { title.textColor = window?.isKeyWindow == true ? .secondaryLabelColor : .tertiaryLabelColor }
}
