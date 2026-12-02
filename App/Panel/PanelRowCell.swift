import AppKit

/// One row: its kind's symbol and its name, dimmed once the server has quit or the shell has exited, and a button at the end that
/// shows while the row is selected or under the pointer: Stop or Start for a server, Close for a terminal.
final class PanelRowCell: NSTableCellView {
  /// Runs when the row's button is clicked.
  var onButton: () -> Void = {}
  private let icon = NSImageView()
  private let name = NSTextField(labelWithString: "")
  private lazy var button = panelButton("xmark", "", target: self, action: #selector(click))

  var showsButton = false {
    didSet { button.isHidden = !showsButton }
  }

  init() {
    super.init(frame: .zero)
    name.lineBreakMode = .byTruncatingTail
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    imageView = icon
    textField = name
    button.isHidden = true

    for view in [icon, name, button] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      icon.widthAnchor.constraint(equalToConstant: 18),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
      name.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -2),
      name.centerYAnchor.constraint(equalTo: centerYAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      button.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelRowCell is built in code") }

  func show(_ row: PanelRows.Row) {
    var state = String(localized: .panelStateRunning)

    if !row.isRunning { state = String(localized: row.isServer ? .panelStateQuit : .panelStateExited) }

    let title = String(localized: row.isServer ? (row.isRunning ? .serverStop : .serverStart) : .terminalClose)
    let symbol = row.isServer ? (row.isRunning ? "stop.fill" : "play.fill") : "xmark"

    icon.image = NSImage(systemSymbolName: row.isServer ? "server.rack" : "terminal", accessibilityDescription: nil)
    icon.alphaValue = row.isRunning ? 1 : 0.5
    name.stringValue = row.name
    name.alphaValue = icon.alphaValue
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    button.toolTip = title
    toolTip = "\(row.name)\n\(state)"
    setAccessibilityLabel(row.name)
    setAccessibilityValue(state)
  }

  @objc private func click() { onButton() }
}

/// The row after the last one, which opens a new terminal.
final class PanelAddCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("add")

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier

    let add = panelButton("plus", String(localized: .menuViewNewTerminal), target: nil, action: #selector(ProjectWindowController.newTerminal(_:)))
    add.translatesAutoresizingMaskIntoConstraints = false
    addSubview(add)
    NSLayoutConstraint.activate([
      add.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      add.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelAddCell is built in code") }
}

/// A row that shows its cell's button while it is selected or under the pointer.
final class PanelRowView: NSTableRowView {
  private var isHovered = false {
    didSet { update() }
  }

  override var isSelected: Bool {
    didSet { update() }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()

    for area in trackingAreas { removeTrackingArea(area) }

    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }

  override func mouseEntered(with event: NSEvent) { isHovered = true }

  override func mouseExited(with event: NSEvent) { isHovered = false }

  override func didAddSubview(_ subview: NSView) {
    super.didAddSubview(subview)
    update()
  }

  private func update() {
    for case let cell as PanelRowCell in subviews { cell.showsButton = isSelected || isHovered }
  }
}

/// A small symbol button for the panel, bordered while the pointer is over it.
@MainActor
func panelButton(_ symbol: String, _ title: String, target: AnyObject?, action: Selector) -> NSButton {
  let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(), target: target, action: action)

  button.bezelStyle = .accessoryBarAction
  button.showsBorderOnlyWhileMouseInside = true
  button.controlSize = .small
  button.toolTip = title
  return button
}
