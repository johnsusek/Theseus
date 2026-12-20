import AppKit
import TheseusCore

/// The Servers table's columns, in their first order. The raw value is the column identifier.
@MainActor
private enum ServerColumn: String, CaseIterable {
  case name, project, command, port

  var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

  var title: String {
    switch self {
    case .name: String(localized: .projectsColumnName)
    case .project: String(localized: .projectsColumnProject)
    case .command: String(localized: .projectsColumnCommand)
    case .port: String(localized: .projectsColumnPort)
    }
  }

  /// The narrowest width, which a column starts at; the table then widens Name and Command to fill itself.
  var width: (minimum: Double, fills: Bool) {
    switch self {
    case .name: (120, true)
    case .project: (100, false)
    case .command: (120, true)
    case .port: (50, false)
    }
  }

  func makeCell() -> NSView {
    switch self {
    case .name: return NameCellView()
    case .project: return TextCellView()
    case .command:
      let cell = TextCellView()
      cell.textField?.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
      cell.textField?.lineBreakMode = .byTruncatingMiddle
      return cell
    case .port:
      let cell = TextCellView()
      cell.textField?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
      return cell
    }
  }

  /// A launch.json that can't be read says why under Command.
  func configure(_ view: NSView, _ server: ProjectsServer) {
    switch self {
    case .name: (view as? NameCellView)?.show(title: server.name, mark: server.mark)
    case .project: (view as? TextCellView)?.show(server.projectName, tip: (server.project.path as NSString).abbreviatingWithTildeInPath)
    case .command: (view as? TextCellView)?.show(server.problem ?? server.command, tip: server.problem ?? server.command)
    case .port: (view as? TextCellView)?.show(server.port)
    }
  }
}

/// The Servers pane's table: a row per server with its state, its project, its command and its port.
final class ServerTable: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
  private let table = NSTableView()
  private let empty = NSTextField(labelWithString: String(localized: .serverNone))
  private(set) var rows: [ProjectsServer] = []
  /// The selection changed.
  var onSelect: () -> Void = {}
  /// A double-click or Return on a row.
  var onOpen: (ProjectsServer) -> Void = { _ in }
  /// The context menu's items for the row clicked.
  var menuItems: (ProjectsServer) -> [NSMenuItem] = { _ in [] }

  var selected: ProjectsServer? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

  override func loadView() {
    for column in ServerColumn.allCases {
      let tableColumn = NSTableColumn(identifier: column.identifier)
      tableColumn.title = column.title
      tableColumn.minWidth = column.width.minimum
      tableColumn.width = column.width.minimum
      tableColumn.resizingMask = column.width.fills ? [.autoresizingMask, .userResizingMask] : .userResizingMask
      table.addTableColumn(tableColumn)
    }

    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.autosaveName = "ProjectsServers"
    table.autosaveTableColumns = true
    table.style = .inset
    table.usesAlternatingRowBackgroundColors = true
    table.rowHeight = 26
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .projectsSectionServers))
    table.menu = NSMenu()
    table.menu?.delegate = self
    table.target = self
    table.doubleAction = #selector(openClicked(_:))

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    empty.font = .preferredFont(forTextStyle: .title3)
    empty.textColor = .secondaryLabelColor
    empty.isHidden = true

    let container = NSView()

    for view in [scroll, empty] {
      view.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(view)
    }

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

  /// Lists `rows`, keeping the selected server selected while it lists. The same servers refresh their cells in place.
  func show(_ rows: [ProjectsServer]) {
    loadViewIfNeeded()
    let selectedId = selected?.id
    let isSame = rows.map(\.id) == self.rows.map(\.id)
    self.rows = rows
    empty.isHidden = !rows.isEmpty

    guard !isSame else { return refreshCells() }

    table.reloadData()
    let index = rows.firstIndex { $0.id == selectedId }
    table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
  }

  private func refreshCells() {
    let visible = table.rows(in: table.visibleRect)

    for row in (visible.lowerBound..<visible.upperBound).clamped(to: rows.indices) {
      for (index, column) in table.tableColumns.enumerated() {
        guard let view = table.view(atColumn: index, row: row, makeIfNecessary: false), let kind = ServerColumn(rawValue: column.identifier.rawValue) else { continue }

        kind.configure(view, rows[row])
      }
    }
  }

  @objc private func openClicked(_ sender: Any?) {
    if rows.indices.contains(table.clickedRow) { onOpen(rows[table.clickedRow]) }
  }

  override func keyDown(with event: NSEvent) {
    guard event.specialKey == .carriageReturn || event.specialKey == .enter, let selected else { return super.keyDown(with: event) }

    onOpen(selected)
  }

  /// A right-click acts on the row clicked, selected or not.
  func menuNeedsUpdate(_ menu: NSMenu) {
    guard rows.indices.contains(table.clickedRow) else { return menu.removeAllItems() }

    menu.items = menuItems(rows[table.clickedRow])
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let tableColumn, let column = ServerColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }

    let view = tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) ?? {
      let cell = column.makeCell()
      cell.identifier = tableColumn.identifier
      return cell
    }()
    column.configure(view, rows[row])
    return view
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
    tableColumn?.identifier == ServerColumn.name.identifier ? rows[row].name : nil
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    onSelect()
  }
}
