import AppKit
import ClaudeWorkspace
import TheseusCore

/// The projects popover: every project with its folder icon and unread count, a check on the window's own, its rows acting like a
/// menu's items. The filter field keeps the keyboard: arrows move the
/// selection, Return or a click brings the project's window forward or opens one, Esc closes, and Tab moves on to the bar's buttons.
/// The + button opens a folder. One is made per opening, so it stops following
/// the workspace once it closes.
final class ProjectPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  unowned let app: AppDelegate
  /// The project of the window the popover belongs to.
  let current: URL
  var onDone: () -> Void = {}
  private let table = NSTableView()
  private lazy var bar = SidebarFilterBar(newTitle: String(localized: .projectOpen), action: #selector(openFolder(_:)), target: self)
  private let grip = PopoverHeightGrip(key: "ProjectPickerHeight")
  private var rows: [ProjectEntry]?
  private var pointer: PointerSelection?
  private var query = ""
  /// Whether each folder exists, read once per opening.
  private var folders: [String: Bool] = [:]

  init(app: AppDelegate, current: URL) {
    self.app = app
    self.current = current
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectPicker is built in code") }

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .sourceList
    // Rows take the height of the sidebar size picked in System Settings.
    table.rowSizeStyle = .default
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(clickRow(_:))
    table.setAccessibilityLabel(String(localized: .projectsTitle))
    pointer = PointerSelection(table) { [unowned self] row in table.selectRowIndexes([row], byExtendingSelection: false) }

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = NSView()

    for child in [scroll, bar] {
      child.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(child)
    }

    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: view.topAnchor),
      bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
    ])
    grip.attach(to: view)
    bar.loopKeyViews()
    grip.onChange = { [unowned self] in fit() }

    bar.show(query: "", sortMenu: nil) { nil }
    bar.onQuery = { [unowned self] query in
      self.query = query
      refresh()
    }
    bar.onCommand = { [unowned self] command in
      switch command {
      case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
      case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
      case #selector(NSResponder.insertNewline(_:)): open(row: table.selectedRow)
      case #selector(NSResponder.cancelOperation(_:)):
        // Esc clears the filter first.
        guard bar.field.stringValue.isEmpty else { return false }

        onDone()
      default: return false
      }

      return true
    }
    keepCurrent(self) { $0.refresh() }
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(bar.field)
  }

  /// Rebuilds the rows when they change, keeping the selected project selected, or selecting the window's own the first time.
  private func refresh() {
    let rows = projectEntries(app.workspace.projects, open: app.openProjects, scratch: app.workspace.scratchDirectory, query: query) { folder in
      if let known = folders[folder.path] { return known }

      let exists = FileManager.default.fileExists(atPath: folder.path)
      folders[folder.path] = exists
      return exists
    }

    guard rows != self.rows else { return }

    let selected = entry(at: table.selectedRow)?.path ?? (self.rows == nil ? current : nil)
    self.rows = rows
    table.reloadData()

    if let row = rows.firstIndex(where: { $0.path.path == selected?.path }) {
      table.selectRowIndexes([row], byExtendingSelection: false)
      table.scrollRowToVisible(row)
    }

    fit()
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    fit()
  }

  /// As tall as the rows, up to the grip's limit.
  private func fit() {
    guard let scroll = table.enclosingScrollView else { return }

    let count = rows?.count ?? 0
    let rowsHeight = count == 0 ? 0 : table.rect(ofRow: count - 1).maxY
    let size = NSSize(width: 320, height: grip.height(rows: rowsHeight, in: scroll))
    if size != preferredContentSize { preferredContentSize = size }
  }

  private func entry(at row: Int) -> ProjectEntry? {
    guard let rows, rows.indices.contains(row) else { return nil }

    return rows[row]
  }

  private func moveSelection(by step: Int) {
    let count = rows?.count ?? 0
    guard count > 0 else { return }

    let selected = table.selectedRow
    let row = selected < 0 ? (step > 0 ? 0 : count - 1) : min(max(selected + step, 0), count - 1)
    table.selectRowIndexes([row], byExtendingSelection: false)
    table.scrollRowToVisible(row)
  }

  /// Lets a drag from the button that opened the popover pick a project on release.
  func trackPress() {
    trackMenuPress(in: table, select: { row in table.selectRowIndexes([row], byExtendingSelection: false) }, open: { open(row: table.selectedRow) })
  }

  @objc private func clickRow(_ sender: Any?) { open(row: table.clickedRow) }

  private func open(row: Int) {
    guard let entry = entry(at: row) else { return }

    onDone()

    if entry.path.path != current.path { app.showProject(at: entry.path) }
  }

  @objc private func openFolder(_ sender: Any?) {
    onDone()
    app.openProject(sender)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows?.count ?? 0 }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MenuRowView() }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let entry = entry(at: row) else { return nil }

    let cell = tableView.makeView(withIdentifier: ProjectCell.identifier, owner: nil) as? ProjectCell ?? ProjectCell()
    cell.show(entry, isCurrent: entry.path.path == current.path)
    return cell
  }
}

/// Finder's icon for `folder`, custom icons included, read once per folder.
@MainActor
func folderIcon(_ folder: URL) -> NSImage {
  if let icon = folderIcons[folder.path] { return icon }

  let icon = NSWorkspace.shared.icon(forFile: folder.path)
  folderIcons[folder.path] = icon
  return icon
}

@MainActor private var folderIcons: [String: NSImage] = [:]
