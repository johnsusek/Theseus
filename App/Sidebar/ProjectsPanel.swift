import AppKit
import ClaudeWorkspace
import TheseusCore

/// A project window's projects column, as Mail lists mailboxes: the projects popover's rows with the window's project selected.
/// Selecting another row switches the window to it; a switch that does not happen puts the selection back.
final class ProjectsPanel: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  unowned let app: AppDelegate
  var current: URL { didSet { selectCurrent() } }
  var onPick: (URL) -> Void = { _ in }
  private let table = NSTableView()
  private var rows: [ProjectEntry] = []
  /// Whether each folder exists, read once per window.
  private var folders: [String: Bool] = [:]

  init(app: AppDelegate, current: URL) {
    self.app = app
    self.current = current
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsPanel is built in code") }

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .sourceList
    table.rowSizeStyle = .default
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .projectsTitle))

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = scroll
    keepCurrent(self) { $0.refresh() }
  }

  private func refresh() {
    let rows = projectEntries(app.workspace.projects, open: [current], query: "") { folder in
      if let known = folders[folder.path] { return known }

      let exists = FileManager.default.fileExists(atPath: folder.path)
      folders[folder.path] = exists
      return exists
    }

    guard rows != self.rows else { return }

    self.rows = rows
    table.reloadData()
    selectCurrent()
  }

  func selectCurrent() {
    guard let row = rows.firstIndex(where: { $0.path.path == current.path }) else { return table.deselectAll(nil) }

    table.selectRowIndexes([row], byExtendingSelection: false)
    table.scrollRowToVisible(row)
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard rows.indices.contains(table.selectedRow) else { return }

    let picked = rows[table.selectedRow].path

    if picked.path != current.path { onPick(picked) }
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let cell = tableView.makeView(withIdentifier: ProjectCell.identifier, owner: nil) as? ProjectCell ?? ProjectCell(checks: false)
    cell.show(rows[row], isCurrent: false)
    return cell
  }
}
