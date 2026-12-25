import AppKit

/// A group box on the start screen: a header row, then one full-width button per entry, each running its own action.
final class StartPanel: NSBox {
  private let column = NSStackView()
  /// What each button does, by its tag.
  private var actions: [() -> Void] = []

  /// `header` lays out in one row across the panel's width.
  init(label: String, header: [NSView]) {
    super.init(frame: .zero)
    boxType = .primary
    titlePosition = .noTitle
    contentViewMargins = NSSize(width: 12, height: 10)
    translatesAutoresizingMaskIntoConstraints = false
    setAccessibilityLabel(label)

    let row = NSStackView(views: header)
    row.orientation = .horizontal
    row.distribution = .fill
    column.addArrangedSubview(row)
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 4
    column.setCustomSpacing(8, after: row)
    column.translatesAutoresizingMaskIntoConstraints = false
    let content = NSView()
    contentView = content
    content.addSubview(column)

    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: content.topAnchor),
      column.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      column.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      row.widthAnchor.constraint(equalTo: column.widthAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("StartPanel is built in code") }

  /// Adds a full-width button with `title` on one line, cut at the tail; its tooltip and accessibility label hold `detail`.
  @discardableResult func addButton(_ title: String, detail: String?, action: @escaping () -> Void) -> NSButton {
    let button = NSButton(title: title, target: nil, action: nil)
    button.image = NSImage(systemSymbolName: "arrow.right.circle", accessibilityDescription: nil)
    button.bezelStyle = .accessoryBarAction
    button.controlSize = .large
    button.imagePosition = .imageLeading
    button.alignment = .left
    button.lineBreakMode = .byTruncatingTail
    button.usesSingleLineMode = true
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    bind(button, to: action)

    if let detail {
      button.toolTip = detail
      button.setAccessibilityLabel(detail)
    }

    column.addArrangedSubview(button)
    button.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    return button
  }

  /// Replaces every row under the header with `rows`, as `addRow(_:)` adds them.
  func setRows(_ rows: [NSView]) {
    for row in column.arrangedSubviews.dropFirst() { row.removeFromSuperview() }

    for row in rows { addRow(row) }
  }

  /// Adds `row`, a view of its own, across the panel's full width, set apart from the row before it.
  func addRow(_ row: NSView) {
    row.translatesAutoresizingMaskIntoConstraints = false

    if let last = column.arrangedSubviews.last, column.arrangedSubviews.count > 1 { column.setCustomSpacing(12, after: last) }

    column.addArrangedSubview(row)
    row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
  }

  /// Makes a click on `control`, a button here or in the header, run `action`.
  func bind(_ control: NSControl, to action: @escaping () -> Void) {
    control.target = self
    control.action = #selector(run(_:))
    control.tag = actions.count
    actions.append(action)
  }

  /// A menu item that runs `action`, for a button's context menu.
  func menuItem(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: #selector(runItem(_:)), keyEquivalent: "")
    item.target = self
    item.tag = actions.count
    actions.append(action)
    return item
  }

  @objc private func run(_ sender: NSControl) { actions[sender.tag]() }

  @objc private func runItem(_ sender: NSMenuItem) { actions[sender.tag]() }
}
