import AppKit
import TheseusCore
import TheseusUI

/// The projects pull-down: every project with its folder icon and the count of its sessions that need input, a check on the window's
/// own. Picking one brings its window forward or opens one; the + button makes a new project. One is made per opening, so it stops
/// following the projects once it closes.
final class ProjectPicker: NSViewController, PullDownList, NSTableViewDataSource, NSTableViewDelegate {
  let table = NSTableView()
  let bar = SidebarFilterBar(newTitle: String(localized: .projectsNew), action: #selector(newProject(_:)))
  /// The project of the window the pull-down belongs to.
  private let current: URL
  /// The projects whose names hold the filter text.
  private let entries: @MainActor (String) -> [ProjectEntry]
  private let onPick: (URL) -> Void
  private let onNew: () -> Void
  private var rows: [ProjectEntry]?
  private var query = ""

  init(current: URL, entries: @escaping @MainActor (String) -> [ProjectEntry], onPick: @escaping (URL) -> Void, onNew: @escaping () -> Void) {
    self.current = current
    self.entries = entries
    self.onPick = onPick
    self.onNew = onNew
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

    bar.setNew(title: String(localized: .projectsNew), action: #selector(newProject(_:)), target: self)
    bar.show(query: "", sortMenu: nil) { nil }
    bar.onQuery = { [unowned self] query in
      self.query = query
      refresh()
    }
    keepCurrent(self) { $0.refresh() }
  }

  /// Rebuilds the rows when they change, keeping the highlighted project, or highlighting the window's own the first time.
  private func refresh() {
    let rows = entries(query)

    guard rows != self.rows else { return }

    let selected = entry(at: table.selectedRow)?.path ?? (self.rows == nil ? current : nil)
    self.rows = rows
    table.reloadData()

    if let row = rows.firstIndex(where: { $0.path.path == selected?.path }) {
      table.selectRowIndexes([row], byExtendingSelection: false)
      table.scrollRowToVisible(row)
    }

    fitPullDown()
  }

  private func entry(at row: Int) -> ProjectEntry? {
    guard let rows, rows.indices.contains(row) else { return nil }

    return rows[row]
  }

  func canPick(_ row: Int) -> Bool { entry(at: row) != nil }

  func pick(_ row: Int) {
    guard let entry = entry(at: row), entry.path.path != current.path else { return }

    onPick(entry.path)
  }

  @objc private func newProject(_ sender: Any?) { onNew() }

  func numberOfRows(in tableView: NSTableView) -> Int { rows?.count ?? 0 }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MenuRowView() }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let entry = entry(at: row) else { return nil }

    let cell = tableView.makeView(withIdentifier: ProjectCell.identifier, owner: nil) as? ProjectCell ?? ProjectCell()
    cell.show(entry, isCurrent: entry.path.path == current.path)
    return cell
  }
}

/// A project's row in the projects pull-down: a check on the window's own project, the folder icon, the name, and how many of its
/// sessions need input.
private final class ProjectCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("ProjectCell")
  private let check = NSImageView()
  private let icon = NSImageView()
  private let name = cellLabel()
  private let waiting = cellLabel(.secondaryLabelColor)

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    textField = name
    imageView = icon
    check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
    check.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    name.setContentHuggingPriority(.defaultLow, for: .horizontal)
    waiting.setContentHuggingPriority(.required, for: .horizontal)
    waiting.setContentCompressionResistancePriority(.required, for: .horizontal)

    let row = NSStackView(views: [check, icon, name, waiting])
    row.spacing = 6
    row.setHuggingPriority(.defaultLow, for: .horizontal)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      check.widthAnchor.constraint(equalToConstant: 12),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectCell is built in code") }

  func show(_ entry: ProjectEntry, isCurrent: Bool) {
    check.alphaValue = isCurrent ? 1 : 0
    icon.image = folderIcon(entry.path)
    name.stringValue = entry.name
    waiting.stringValue = entry.waiting > 0 ? String(entry.waiting) : ""
    waiting.isHidden = entry.waiting == 0
    toolTip = projectTip(entry.path, abbreviated: false)
    setAccessibilityLabel(entry.name)
  }
}
