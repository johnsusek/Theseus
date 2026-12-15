import AppKit

/// One kind's table. Its column widths, order and sort are saved under the kind's name.
@MainActor
final class OrganizerTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
  let scroll = NSScrollView()
  private let table = NSTableView()
  private let columns: [OrganizerColumn]
  private var rows: [OrganizerRow] = []
  /// Runs when the selected rows change.
  var onSelect: () -> Void = {}

  var selectedRows: [OrganizerRow] { table.selectedRowIndexes.filter { $0 < rows.count }.map { rows[$0] } }

  init(section: OrganizerSection) {
    columns = section.columns
    super.init()

    for column in columns {
      let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))

      tableColumn.title = column.title
      tableColumn.width = column.width
      tableColumn.minWidth = 40
      tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
      tableColumn.headerCell.alignment = column.isTrailing ? .right : .left
      table.addTableColumn(tableColumn)
    }

    table.style = .fullWidth
    table.usesAlternatingRowBackgroundColors = true
    table.allowsMultipleSelection = true
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(section.title)
    table.autosaveName = "Organizer.\(section.rawValue)"
    table.autosaveTableColumns = true

    if table.sortDescriptors.isEmpty, let first = columns.first { table.sortDescriptors = [NSSortDescriptor(key: first.rawValue, ascending: true)] }

    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
  }

  /// Shows `rows` in the table's sort, keeping the selected rows that are still there.
  func show(_ rows: [OrganizerRow]) {
    let selected = Set(selectedRows.map(\.id))

    self.rows = sorted(rows)
    table.reloadData()
    table.selectRowIndexes(IndexSet(self.rows.indices.filter { selected.contains(self.rows[$0].id) }), byExtendingSelection: false)
  }

  /// Selects the row with `id` and scrolls to it, for a jump from Doctor.
  func select(_ id: String) {
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return }

    table.selectRowIndexes([index], byExtendingSelection: false)
    table.scrollRowToVisible(index)
    table.window?.makeFirstResponder(table)
  }

  private func sorted(_ rows: [OrganizerRow]) -> [OrganizerRow] {
    guard let descriptor = table.sortDescriptors.first, let column = descriptor.key.flatMap(OrganizerColumn.init) else { return rows }

    return rows.sorted { left, right in
      let (first, second) = (left.values[column] ?? .text(""), right.values[column] ?? .text(""))
      return descriptor.ascending ? first.precedes(second) : second.precedes(first)
    }
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let column = tableColumn.flatMap({ OrganizerColumn(rawValue: $0.identifier.rawValue) }) else { return nil }

    let value = rows[row].values[column] ?? .text("")

    if case .check(let isOn) = value {
      let identifier = NSUserInterfaceItemIdentifier("check")
      let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSImageView ?? NSImageView()

      cell.identifier = identifier
      cell.image = isOn ? NSImage(systemSymbolName: "checkmark", accessibilityDescription: column.title) : nil
      return cell
    }

    let identifier = NSUserInterfaceItemIdentifier("text")
    let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? OrganizerTextCell ?? OrganizerTextCell()
    let style: (symbol: String, tint: NSColor, title: String?)? = if case .status(let status?) = value { serverStatusStyle(status) } else { nil }

    cell.identifier = identifier
    cell.symbol.image = style.flatMap { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) }
    cell.symbol.contentTintColor = style?.tint
    cell.symbol.isHidden = style == nil
    cell.textField?.stringValue = value.text
    cell.textField?.alignment = column.isTrailing ? .right : .left
    return cell
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { columns.first.flatMap { rows[row].values[$0]?.text } }

  func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { show(rows) }

  func tableViewSelectionDidChange(_ notification: Notification) { onSelect() }
}

/// A text cell, led by a status symbol in the Status column.
private final class OrganizerTextCell: NSTableCellView {
  let symbol = NSImageView()

  init() {
    super.init(frame: .zero)

    let field = NSTextField(labelWithString: "")
    let stack = NSStackView(views: [symbol, field])

    field.lineBreakMode = .byTruncatingTail
    field.allowsExpansionToolTips = true
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    symbol.setContentHuggingPriority(.required, for: .horizontal)
    stack.spacing = 4
    stack.translatesAutoresizingMaskIntoConstraints = false
    textField = field
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("OrganizerTextCell is built in code") }
}
