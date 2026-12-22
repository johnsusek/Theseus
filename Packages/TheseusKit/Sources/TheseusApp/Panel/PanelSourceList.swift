import AppKit
import TheseusCore
import TheseusUI

/// The bottom panel's rows as a list, servers, then Claude's shells, then terminals, over a bar with a + button that opens a new terminal. Picking a row shows its output;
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

  init(panel: BottomPanel) {
    self.panel = panel
    super.init(frame: .zero)

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
    let scroll = NSScrollView()
    let menu = NSMenu()

    // Autoresizing keeps the column's difference from the table's width, so both start at zero, and no minimum stops the column shrinking with the table.
    column.resizingMask = .autoresizingMask
    column.minWidth = 0
    column.width = 0
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .fullWidth
    table.rowHeight = 24
    table.backgroundColor = .clear
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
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
    let isRunning = shown[row].isRunning

    cell.identifier = identifier
    cell.show(shown[row])
    cell.onButton = { [unowned self] in
      switch id {
      case .job: panel.toggleServer(id, shownRunning: isRunning)
      case .shell: panel.stopShell(id)
      case .terminal: panel.closeTerminal(id)
      }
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

  /// Each row item carries its row, since rows can change under an open menu; a click below the last row offers New Terminal alone.
  func menuNeedsUpdate(_ menu: NSMenu) {
    let row = shown.indices.contains(table.clickedRow) ? shown[table.clickedRow] : nil
    let item = { (title: LocalizedStringResource, action: Selector) in
      let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = row?.id
      return item
    }

    menu.removeAllItems()

    if case .job(let job) = row?.id {
      let errors = item(.serverLogErrors, #selector(toggleRowErrors(_:)))
      errors.state = panel.onlyErrors ? .on : .off
      menu.items = panel.servers.items(for: job) + [item(.serverLogOpenFile, #selector(openRowLogFile(_:))), errors]
    } else if row?.isShell == true {
      menu.addItem(item(.serverStop, #selector(stopShellRow(_:))))
    } else if row != nil {
      menu.addItem(item(.terminalClose, #selector(closeTerminalRow(_:))))
    }

    if row != nil { menu.addItem(.separator()) }

    menu.addItem(withTitle: String(localized: .menuProjectNewTerminal), action: #selector(ProjectWindowController.newTerminal(_:)), keyEquivalent: "")
  }

  // These selectors differ from the menu bar's, because this view sits in the responder chain ahead of the window controller.
  @objc private func openRowLogFile(_ sender: NSMenuItem) {
    if let row = sender.representedObject as? PanelRows.Source { panel.openLogFile(row) }
  }

  @objc private func toggleRowErrors(_ sender: NSMenuItem) { panel.onlyErrors.toggle() }

  @objc private func stopShellRow(_ sender: NSMenuItem) {
    if let row = sender.representedObject as? PanelRows.Source { panel.stopShell(row) }
  }

  @objc private func closeTerminalRow(_ sender: NSMenuItem) {
    if let row = sender.representedObject as? PanelRows.Source { panel.closeTerminal(row) }
  }
}
