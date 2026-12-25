import AppKit
import TheseusCore
import TheseusUI

/// The changed files pull-down: the files git has changes to in one list sorted by path, each with its folder and git's mark, narrowed
/// to the paths holding the filter field's text. Picking a file shows it in the Viewer; a deleted file is dimmed and can't be picked.
final class ChangedFilesPicker: NSViewController, PullDownList, NSTableViewDataSource, NSTableViewDelegate {
  let table = NSTableView()
  let bar = SidebarFilterBar()
  private let rootPath: String
  private let git: UncommittedFiles
  private let onPick: (URL) -> Void
  /// The shown files' absolute paths.
  private var rows: [String] = []
  private var changes: [String: FileChange] = [:]
  private var query = ""

  init(root: URL, git: UncommittedFiles, onPick: @escaping (URL) -> Void) {
    rootPath = root.standardizedFileURL.path
    self.git = git
    self.onPick = onPick
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ChangedFilesPicker is built in code") }

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .sourceList
    table.rowSizeStyle = .default
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .toolbarChangedFiles))

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = scroll

    bar.show(query: "", sortMenu: nil) { nil }
    bar.onQuery = { [unowned self] query in
      self.query = query
      refresh()
    }
    keepCurrent(self) { $0.refresh() }
  }

  private func relativePath(_ path: String) -> String { path.hasPrefix(rootPath + "/") ? String(path.dropFirst(rootPath.count + 1)) : path }

  /// Rebuilds the rows when the files or the filter change, keeping the highlighted file.
  private func refresh() {
    let changes = git.paths
    let rows = changes.keys
      .filter { query.isEmpty || relativePath($0).localizedCaseInsensitiveContains(query) }
      .sorted { relativePath($0).localizedStandardCompare(relativePath($1)) == .orderedAscending }
    guard rows != self.rows || changes != self.changes else { return }

    let selected = path(at: table.selectedRow)
    self.rows = rows
    self.changes = changes
    table.reloadData()

    if let row = selected.flatMap(rows.firstIndex(of:)) { table.selectRowIndexes([row], byExtendingSelection: false) }

    fitPullDown()
  }

  private func path(at row: Int) -> String? { rows.indices.contains(row) ? rows[row] : nil }

  func canPick(_ row: Int) -> Bool { path(at: row).map { changes[$0] != .deleted } == true }

  func pick(_ row: Int) {
    guard canPick(row), let path = path(at: row) else { return }

    onPick(URL(filePath: path))
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MenuRowView() }

  /// A row names the file, then its folder in the tertiary color.
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let path = path(at: row) else { return nil }

    let relative = relativePath(path)
    let folder = (relative as NSString).deletingLastPathComponent
    let change = changes[path]
    let cell = tableView.makeView(withIdentifier: FileCell.identifier, owner: nil) as? FileCell ?? FileCell()
    cell.show(name: (path as NSString).lastPathComponent, icon: NSWorkspace.shared.icon(forFile: path), dimmed: change == .deleted, change: change, unwatched: false, detail: folder.isEmpty ? nil : folder)
    cell.detailColor = .tertiaryLabelColor
    cell.toolTip = relative
    return cell
  }
}
