import AppKit
import TheseusCore

/// A config pane's table: a row per item under the column titles its section gives, sorted by a click on a header.
final class ConfigTable: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
  /// The raw value is the column identifier and the sort key.
  private enum Column: String, CaseIterable {
    case name, kind, project, detail, note

    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

    /// The narrowest width and the first; Name and the detail widen to fill the table.
    var width: (minimum: Double, first: Double, fills: Bool) {
      switch self {
      case .name: (140, 200, true)
      case .kind: (70, 84, false)
      case .project: (100, 160, false)
      case .detail: (160, 340, true)
      case .note: (70, 70, false)
      }
    }
  }

  private let section: ProjectsSection
  private let table = NSTableView()
  private let empty: NSTextField
  private(set) var rows: [ConfigRow] = []
  /// The selection changed.
  var onSelect: () -> Void = {}
  /// A double-click or Return on a row, or Show in Viewer.
  var onOpen: (ConfigRow) -> Void = { _ in }
  var onReveal: (ConfigRow) -> Void = { _ in }

  var selected: ConfigRow? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

  init(section: ProjectsSection) {
    self.section = section
    empty = NSTextField(labelWithString: section.emptyTitle)
    super.init(nibName: nil, bundle: nil)
    empty.isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConfigTable is built in code") }

  override func loadView() {
    for column in Column.allCases {
      let tableColumn = NSTableColumn(identifier: column.identifier)
      tableColumn.title = title(of: column)
      tableColumn.minWidth = column.width.minimum
      tableColumn.width = column.width.first
      tableColumn.resizingMask = column.width.fills ? [.autoresizingMask, .userResizingMask] : .userResizingMask
      // Updated sorts newest first; a version or a tool count sorts up.
      tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column != .note || section == .plugins || section == .mcpServers)
      table.addTableColumn(tableColumn)
    }

    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.autosaveName = "ProjectsConfig.\(section.rawValue)"
    table.autosaveTableColumns = true
    table.sortDescriptors = [NSSortDescriptor(key: Column.name.rawValue, ascending: true)]
    table.style = .inset
    table.usesAlternatingRowBackgroundColors = true
    table.rowHeight = 26
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.doubleAction = #selector(openClicked(_:))
    table.menu = NSMenu()
    table.menu?.delegate = self
    table.setAccessibilityLabel(section.title)

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    empty.font = .preferredFont(forTextStyle: .title3)
    empty.textColor = .secondaryLabelColor
    empty.translatesAutoresizingMaskIntoConstraints = false

    let container = NSView()
    container.addSubview(scroll)
    container.addSubview(empty)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: container.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      empty.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: container.centerYAnchor)
    ])
    view = container
  }

  private func title(of column: Column) -> String {
    switch column {
    case .name: String(localized: .projectsConfigColumnName)
    case .kind: section.kindTitle
    case .project: String(localized: .projectsColumnProject)
    case .detail: section.detailTitle
    case .note: section.noteTitle
    }
  }

  /// Lists `rows` in the header's order, keeping the selected item selected while it lists.
  func show(_ rows: [ConfigRow]) {
    let kept = selected?.id
    self.rows = sorted(rows)
    table.reloadData()
    empty.isHidden = !self.rows.isEmpty
    table.selectRowIndexes(IndexSet(self.rows.indices.filter { self.rows[$0].id == kept }), byExtendingSelection: false)
  }

  /// The header's order, then name and project to break ties.
  private func sorted(_ rows: [ConfigRow]) -> [ConfigRow] {
    guard let descriptor = table.sortDescriptors.first, let column = descriptor.key.flatMap(Column.init) else { return rows }

    return rows.sorted { first, second in
      for key in [column, .name, .project] {
        let order = compare(first, second, by: key)

        if order != .orderedSame { return (order == .orderedAscending) == descriptor.ascending }
      }

      return false
    }
  }

  private func compare(_ first: ConfigRow, _ second: ConfigRow, by column: Column) -> ComparisonResult {
    switch column {
    case .name: first.name.localizedStandardCompare(second.name)
    case .kind: first.kind.localizedStandardCompare(second.kind)
    case .project: first.projectName.localizedStandardCompare(second.projectName)
    case .detail: first.detail.localizedStandardCompare(second.detail)
    case .note:
      if let date = first.date, let other = second.date { date.compare(other) } else { first.note.localizedStandardCompare(second.note) }
    }
  }

  // MARK: Keys and menus

  @objc private func openClicked(_ sender: Any?) {
    guard table.clickedRow >= 0 else { return }

    onOpen(rows[table.clickedRow])
  }

  override func keyDown(with event: NSEvent) {
    guard event.specialKey == .carriageReturn || event.specialKey == .enter, let selected else { return super.keyDown(with: event) }

    onOpen(selected)
  }

  /// Acts on the row clicked, which keeps the selection as it is.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    guard table.clickedRow >= 0 else { return }

    let row = rows[table.clickedRow]
    let show = menu.addItem(withTitle: String(localized: .transcriptShowInViewer), action: row.project == nil || row.file == nil ? nil : #selector(showInViewer(_:)), keyEquivalent: "")
    let reveal = menu.addItem(withTitle: String(localized: .changesReveal), action: row.file == nil ? nil : #selector(revealInFinder(_:)), keyEquivalent: "")

    for item in [show, reveal] {
      item.target = self
      item.representedObject = row
    }
  }

  @objc private func showInViewer(_ sender: NSMenuItem) {
    guard let row = sender.representedObject as? ConfigRow else { return }

    onOpen(row)
  }

  @objc private func revealInFinder(_ sender: NSMenuItem) {
    guard let row = sender.representedObject as? ConfigRow else { return }

    onReveal(row)
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }

    let item = rows[row]

    if column == .name {
      let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? NameCellView ?? NameCellView()
      cell.identifier = tableColumn.identifier
      cell.show(title: item.name, mark: Mark(symbol: section.symbol))
      return cell
    }

    let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? TextCellView ?? textCell(column)

    switch column {
    case .kind: cell.show(item.kind)
    case .project: cell.show(item.projectName, tip: item.project.map { ($0.path as NSString).abbreviatingWithTildeInPath })
    case .detail: cell.show(item.detail, tip: item.detail.isEmpty ? nil : item.detail)
    case .note, .name: cell.show(item.date.map { updatedText($0, now: .now) } ?? item.note)
    }

    return cell
  }

  /// Paths and commands keep both ends when they truncate; the last column's digits line up.
  private func textCell(_ column: Column) -> TextCellView {
    let cell = TextCellView()
    cell.identifier = column.identifier

    if column == .detail, section == .instructions || section == .mcpServers { cell.textField?.lineBreakMode = .byTruncatingMiddle }

    if column == .note { cell.textField?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }

    return cell
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
    tableColumn?.identifier == Column.name.identifier ? rows[row].name : nil
  }

  func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
    show(rows)
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    onSelect()
  }
}
