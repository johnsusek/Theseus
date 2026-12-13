import AppKit
import TheseusCore

/// The bottom panel's rows as a list, servers then terminals, over a bar with a + button that opens a new terminal. Picking a row shows its output;
/// a click or Return on a terminal's row also gives its shell the keyboard, so the arrow keys can pass over terminals.
final class PanelSourceList: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
  let table = ListTableView()
  /// Runs after the user picks another row.
  var onSelect: () -> Void = {}
  /// Runs on a click or Return on a row.
  var onOpen: () -> Void = {}
  private let panel: BottomPanel
  private var shown: [PanelRows.Row] = []
  private var isRefreshing = false
  /// The row the open context menu is for, nil for a click below the last row. Rows can change under an open menu.
  private var menuRow: PanelRows.Source?

  init(panel: BottomPanel) {
    self.panel = panel
    super.init(frame: .zero)

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
    let scroll = NSScrollView()
    let menu = NSMenu()

    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .fullWidth
    table.rowHeight = 24
    table.backgroundColor = .clear
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    // Autoresizing keeps any gap between the column and the table, and the column cannot shrink with a table narrower than its minimum, so it is refitted after each resize.
    Task { [weak self] in
      for await _ in NotificationCenter.default.notifications(named: NSView.frameDidChangeNotification, object: self?.table) { self?.table.sizeLastColumnToFit() }
    }
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(open)
    table.onReturn = { [unowned self] in onOpen() }
    table.setAccessibilityLabel(String(localized: .panelSources))
    menu.delegate = self
    table.menu = menu
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scroll)

    let add = panelButton("plus", String(localized: .menuProjectNewTerminal), target: nil, action: #selector(ProjectWindowController.newTerminal(_:)))
    add.translatesAutoresizingMaskIntoConstraints = false
    addSubview(add)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: topAnchor),
      scroll.bottomAnchor.constraint(equalTo: add.topAnchor, constant: -2),
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
      add.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
      add.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelSourceList is built in code") }

  /// Shows the model's rows and selection. The table's own selection changes are not the user's while this runs.
  func refresh() {
    let rows = panel.rows

    isRefreshing = true
    defer { isRefreshing = false }

    if rows.list != shown {
      shown = rows.list
      table.reloadData()
    }

    guard let index = shown.firstIndex(where: { $0.id == rows.selectedId }), table.selectedRow != index else { return }

    table.selectRowIndexes([index], byExtendingSelection: false)
    table.scrollRowToVisible(index)
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let identifier = NSUserInterfaceItemIdentifier("source")
    let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? PanelRowCell ?? PanelRowCell()
    let id = shown[row].id

    cell.identifier = identifier
    cell.show(shown[row])
    cell.onButton = { [unowned self] in
      guard case .terminal = id else { return panel.toggleServer(id) }

      panel.closeTerminal(id)
    }
    return cell
  }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PanelRowView() }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { shown[row].name }

  /// A click below the last row empties the table's selection, which the model does not allow, so its row is selected again.
  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isRefreshing else { return }

    guard shown.indices.contains(table.selectedRow) else { return refresh() }

    panel.select(shown[table.selectedRow].id)
    onSelect()
  }

  @objc private func open() {
    if shown.indices.contains(table.clickedRow) { onOpen() }
  }

  // MARK: Context menu

  func menuNeedsUpdate(_ menu: NSMenu) {
    let row = shown.indices.contains(table.clickedRow) ? shown[table.clickedRow] : nil

    menuRow = row?.id
    menu.removeAllItems()

    if let row, row.isServer {
      let run = menu.addItem(withTitle: String(localized: row.isRunning ? .serverStop : .serverStart), action: #selector(toggleServer(_:)), keyEquivalent: "")

      run.target = self
      run.tag = row.isRunning ? 1 : 0
      menu.addItem(withTitle: String(localized: .serverLogOpenFile), action: #selector(openLogFile), keyEquivalent: "").target = self

      let errors = menu.addItem(withTitle: String(localized: .serverLogErrors), action: #selector(toggleErrors), keyEquivalent: "")

      errors.target = self
      errors.state = panel.onlyErrors ? .on : .off
    } else if row != nil {
      menu.addItem(withTitle: String(localized: .terminalClose), action: #selector(closeTerminal), keyEquivalent: "").target = self
    }

    if row != nil { menu.addItem(.separator()) }

    menu.addItem(withTitle: String(localized: .menuProjectNewTerminal), action: #selector(ProjectWindowController.newTerminal(_:)), keyEquivalent: "")
  }

  /// A menu left open can be stale, so a server that stopped or started by now stays as it is.
  @objc private func toggleServer(_ sender: NSMenuItem) {
    guard let menuRow, panel.server(menuRow)?.isRunning == (sender.tag == 1) else { return }

    panel.toggleServer(menuRow)
  }

  @objc private func openLogFile() {
    if let menuRow { panel.openLogFile(menuRow) }
  }

  @objc private func toggleErrors() { panel.onlyErrors.toggle() }

  @objc private func closeTerminal() {
    if let menuRow { panel.closeTerminal(menuRow) }
  }
}
