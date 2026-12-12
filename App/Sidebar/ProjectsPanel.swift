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
  private var folders = ProjectFolderLookup()

  init(app: AppDelegate, current: URL) {
    self.app = app
    self.current = current
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsPanel is built in code") }

  override func loadView() {
    let scroll = projectListScrollView(table, owner: self)
    view = scroll
    keepCurrent(self) { $0.refresh() }
  }

  private func refresh() {
    let rows = projectEntries(app.workspace.projects, open: [current], query: "") { folders.exists($0) }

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
