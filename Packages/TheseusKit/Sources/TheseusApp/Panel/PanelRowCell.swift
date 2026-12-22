import AppKit
import TheseusCore
import TheseusUI

/// One row: its kind's symbol and its name, dimmed once the server has quit or the shell has exited, and a button at the end that
/// shows while the row is selected or under the pointer: Stop or Start for a server, Stop for Claude's shell, Close for a terminal.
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

    if !row.isRunning { state = String(localized: row.isJob ? .panelStateQuit : .panelStateExited) }

    var title = String(localized: .terminalClose)
    var symbol = "xmark"
    let iconName: String

    if row.isJob || row.isShell {
      title = String(localized: row.isRunning ? .serverStop : .serverStart)
      symbol = row.isRunning ? "stop.fill" : "play.fill"
    }

    switch row.id {
    case .job(.task): iconName = "hammer"
    case .job(.server): iconName = "server.rack"
    case .shell: iconName = "sparkle"
    case .terminal: iconName = "terminal"
    }

    icon.image = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)
    icon.contentTintColor = row.isRunning ? nil : .tertiaryLabelColor
    name.stringValue = row.name
    name.textColor = row.isRunning ? .labelColor : .secondaryLabelColor
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    button.toolTip = title
    toolTip = "\(row.name)\n\(state)"
    setAccessibilityLabel(row.name)
    setAccessibilityValue(state)
  }

  @objc private func click() { onButton() }
}

/// A row that shows its cell's button while it is selected or under the pointer.
final class PanelRowView: NSTableRowView {
  private var isHovered = false {
    didSet { update() }
  }

  override var isSelected: Bool {
    didSet { update() }
  }

  private lazy var hoverArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)

  override func updateTrackingAreas() {
    super.updateTrackingAreas()

    if !trackingAreas.contains(hoverArea) { addTrackingArea(hoverArea) }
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

/// A small symbol-only button for the panel.
@MainActor
func panelButton(_ symbol: String, _ title: String, target: AnyObject?, action: Selector) -> NSButton {
  let button = SymbolButton(symbol: symbol, label: title, target: target, action: action)
  button.controlSize = .small
  return button
}
