import AppKit

/// One row: its kind's symbol and its name, dimmed once the server has quit or the shell has exited.
final class PanelRowCell: NSTableCellView {
  init() {
    super.init(frame: .zero)

    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")

    name.lineBreakMode = .byTruncatingTail
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    imageView = icon
    textField = name

    for view in [icon, name] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      icon.widthAnchor.constraint(equalToConstant: 18),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
      name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      name.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelRowCell is built in code") }

  func show(_ row: PanelRows.Row) {
    var state = String(localized: .panelStateRunning)

    if !row.isRunning { state = String(localized: row.isServer ? .panelStateQuit : .panelStateExited) }

    imageView?.image = NSImage(systemSymbolName: row.isServer ? "server.rack" : "terminal", accessibilityDescription: nil)
    textField?.stringValue = row.name
    alphaValue = row.isRunning ? 1 : 0.5
    toolTip = "\(row.name)\n\(state)"
    setAccessibilityLabel(row.name)
    setAccessibilityValue(state)
  }
}
