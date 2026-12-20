import AppKit
import TheseusCore

/// The Doctor pane's list of problems: each one's mark and title, what it is about, its area and its project.
final class DoctorTable: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
  private enum Column: String, CaseIterable {
    case problem, item, area, project

    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

    var title: String {
      switch self {
      case .problem: String(localized: .projectsDoctorColumnProblem)
      case .item: String(localized: .projectsDoctorColumnItem)
      case .area: String(localized: .projectsDoctorColumnArea)
      case .project: String(localized: .projectsColumnProject)
      }
    }

    var width: CGFloat {
      switch self {
      case .problem: 260
      case .item: 180
      case .area: 100
      case .project: 160
      }
    }
  }

  private let table = NSTableView()
  private let empty = NSTextField(labelWithString: String(localized: .projectsDoctorNone))
  private var rows: [DoctorProblem] = []
  private var isReloading = false
  /// The selection changed.
  var onSelect: () -> Void = {}
  /// The context menu's items for the problem it acts on.
  var menuItems: (DoctorProblem) -> [NSMenuItem] = { _ in [] }

  var selected: DoctorProblem? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

  override func loadView() {
    for column in Column.allCases {
      let tableColumn = NSTableColumn(identifier: column.identifier)
      tableColumn.title = column.title
      tableColumn.width = column.width
      tableColumn.minWidth = 60
      table.addTableColumn(tableColumn)
    }

    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.autosaveName = "ProjectsDoctor"
    table.autosaveTableColumns = true
    table.style = .inset
    table.usesAlternatingRowBackgroundColors = true
    table.rowHeight = 26
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .projectsDoctorProblems))
    table.menu = NSMenu()
    table.menu?.delegate = self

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

  /// Lists `problems`, keeping the selected one selected while it is still listed.
  func show(_ problems: [DoctorProblem]) {
    loadViewIfNeeded()
    let before = selected
    isReloading = true
    rows = problems
    table.reloadData()
    let index = rows.firstIndex { $0.id == before?.id }
    table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
    isReloading = false
    empty.isHidden = !rows.isEmpty

    if selected != before { onSelect() }
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }

    let problem = rows[row]
    let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView ?? makeCell(column)

    switch column {
    case .problem:
      cell.textField?.stringValue = problem.title
      cell.imageView?.image = problem.mark
      cell.imageView?.contentTintColor = problem.markColor
    case .item:
      cell.textField?.stringValue = problem.item
      cell.toolTip = problem.item
    case .area: cell.textField?.stringValue = problem.areaTitle
    case .project:
      cell.textField?.stringValue = problem.projectTitle
      cell.toolTip = problem.project.map { ($0.path as NSString).abbreviatingWithTildeInPath }
    }

    return cell
  }

  private func makeCell(_ column: Column) -> NSTableCellView {
    let cell = NSTableCellView()
    let label = cellLabel(column == .area || column == .project ? .secondaryLabelColor : .labelColor)
    cell.identifier = column.identifier
    cell.textField = label
    cell.addSubview(label)

    if column == .item { label.lineBreakMode = .byTruncatingMiddle }

    var leading = label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)

    if column == .problem {
      let image = NSImageView()
      image.translatesAutoresizingMaskIntoConstraints = false
      image.setContentHuggingPriority(.required, for: .horizontal)
      cell.imageView = image
      cell.addSubview(image)
      NSLayoutConstraint.activate([
        image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
        image.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
      ])
      leading = label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6)
    }

    NSLayoutConstraint.activate([
      leading,
      label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
      label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
    ])
    return cell
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading else { return }

    onSelect()
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { rows[row].title }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard rows.indices.contains(table.clickedRow) else { return menu.removeAllItems() }

    menu.items = menuItems(rows[table.clickedRow])
  }
}
