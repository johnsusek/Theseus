import AppKit
import ConversationKit
import TheseusUI

/// A column of a section pane's table.
@MainActor
struct PaneColumn<Row> {
  let id: String
  let title: String
  /// The width the column starts at.
  let width: Double
  /// The narrowest width, `width` when nil.
  var minimum: Double?
  /// Whether the column widens with the table.
  var fills = false
  /// The order a first click on the header sorts in; nil for a column that doesn't sort.
  var sortsAscending: Bool?
  /// The header's tip, for a column whose values need a word on what they mean.
  var headerTip: String?
  let makeCell: @MainActor () -> NSTableCellView
  let show: @MainActor (NSTableCellView, Row) -> Void
}

@MainActor
extension PaneColumn {
  /// A column of text, with a tip where `tip` gives one. `style` sets the label up once, as for a font or a truncation.
  static func text(_ id: String, _ title: String, width: Double, minimum: Double? = nil, fills: Bool = false, sortsAscending: Bool? = nil, style: @escaping @MainActor (NSTextField) -> Void = { _ in }, tip: @escaping @MainActor (Row) -> String? = { _ in nil }, _ text: @escaping @MainActor (Row) -> String) -> PaneColumn {
    PaneColumn(id: id, title: title, width: width, minimum: minimum, fills: fills, sortsAscending: sortsAscending, makeCell: {
      let cell = TextCellView()

      if let label = cell.textField { style(label) }

      return cell
    }, show: { cell, row in (cell as? TextCellView)?.show(text(row), tip: tip(row)) })
  }

  /// A column of checkboxes, which `PaneTable.onToggle` answers; `check` gives a row's state, nil for a row without a switch, and
  /// whether it can change.
  static func check(_ id: String, _ title: String, label: String, _ check: @escaping @MainActor (Row) -> (state: NSControl.StateValue, isEnabled: Bool)?) -> PaneColumn {
    PaneColumn(id: id, title: title, width: headerWidth(title), makeCell: { CheckCellView(label: label) }, show: { cell, row in (cell as? CheckCellView)?.show(check(row)) })
  }

  /// A column of symbols only, each centered with its label as the tip, as narrow as its header allows. It sorts up on a first click.
  static func mark(_ id: String, _ title: String, _ mark: @escaping @MainActor (Row) -> Mark?) -> PaneColumn {
    PaneColumn(id: id, title: title, width: headerWidth(title), sortsAscending: true, makeCell: { MarkCellView() }, show: { cell, row in
      let shown = mark(row)
      (cell as? MarkCellView)?.mark.show(shown)
      cell.toolTip = shown?.label
    })
  }

  /// The narrowest width that shows `title` in the header in full, and no narrower than a checkbox or a symbol.
  private static func headerWidth(_ title: String) -> Double { max(NSTableHeaderCell(textCell: title).cellSize.width + 10, 26) }

  /// A column of names, each after its mark, in secondary text where `isDimmed` says, with `tip` in place of the name as the tip
  /// where it gives one.
  static func name(_ id: String, _ title: String, width: Double, minimum: Double? = nil, fills: Bool = true, sortsAscending: Bool? = nil, isDimmed: @escaping @MainActor (Row) -> Bool = { _ in false }, tip: @escaping @MainActor (Row) -> String? = { _ in nil }, _ name: @escaping @MainActor (Row) -> (title: String, mark: Mark?)) -> PaneColumn {
    PaneColumn(id: id, title: title, width: width, minimum: minimum, fills: fills, sortsAscending: sortsAscending, makeCell: { NameCellView() }, show: { cell, row in
      let shown = name(row)
      (cell as? NameCellView)?.show(title: shown.title, mark: shown.mark, isDimmed: isDimmed(row))

      if let tip = tip(row) { cell.toolTip = tip }
    })
  }
}

/// A symbol centered in its cell.
final class MarkCellView: NSTableCellView {
  let mark = MarkView()

  init() {
    super.init(frame: .zero)
    mark.translatesAutoresizingMaskIntoConstraints = false
    addSubview(mark)
    NSLayoutConstraint.activate([
      mark.centerXAnchor.constraint(equalTo: centerXAnchor),
      mark.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("MarkCellView is built in code") }
}

/// A checkbox centered in its cell.
final class CheckCellView: NSTableCellView {
  let box = NSButton(checkboxWithTitle: "", target: nil, action: nil)

  init(label: String) {
    super.init(frame: .zero)
    box.allowsMixedState = true
    box.setAccessibilityLabel(label)
    box.translatesAutoresizingMaskIntoConstraints = false
    addSubview(box)
    NSLayoutConstraint.activate([
      box.centerXAnchor.constraint(equalTo: centerXAnchor),
      box.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("CheckCellView is built in code") }

  func show(_ check: (state: NSControl.StateValue, isEnabled: Bool)?) {
    box.isHidden = check == nil
    box.state = check?.state ?? .off
    box.isEnabled = check?.isEnabled ?? false
  }
}

/// A pane's table as Back and Forward see it: the selected row's id, and selecting a row by its id again.
@MainActor
protocol RowSelecting: AnyObject {
  var selectedId: AnyHashable? { get }
  func select(id: AnyHashable?)
}

/// What a row dragged within a pane's table carries: its offset.
private let paneRowType = NSPasteboard.PasteboardType("net.johnsolo.Theseus.pane-row")

/// A section pane's table: its rows under the pane's columns, a centered line when it lists none, Return or a double-click to open a
/// row, and a context menu for the row clicked, selected or not. The pane orders the rows; a header click asks it to again.
final class PaneTable<Row>: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, RowSelecting {
  private let table = ListTableView()
  /// The row Back or Forward asked for before it listed, selected by the next listing if it holds it and dropped either way.
  private var wanted: AnyHashable?
  private let empty: NSTextField
  private let columns: [String: PaneColumn<Row>]
  private let id: (Row) -> AnyHashable
  private let typeSelect: (Row) -> String
  private var isReloading = false
  private(set) var rows: [Row] = []
  /// The selected row changed to another.
  var onSelect: () -> Void = {}
  /// Return or a double-click on a row.
  var onOpen: (Row) -> Void = { _ in }
  /// The context menu's items for the row clicked.
  var menuItems: (Row) -> [NSMenuItem] = { _ in [] }
  /// A header click picked another order.
  var onSort: () -> Void = {}
  /// A click on a row's checkbox, or Space on the selected row; nil for a table without checkboxes.
  var onToggle: ((Row) -> Void)? {
    didSet { table.onSpace = onToggle.map { toggle in { [unowned self] in selected.map(toggle) } } }
  }
  /// A row dragged above the row at an offset, with the dragged row's offset; nil while the rows can't be put in another order.
  var onMove: ((IndexSet, Int) -> Void)?
  /// The Delete key on the selected row; nil for a table whose rows the key leaves.
  var onDelete: (() -> Void)? {
    didSet { table.onDelete = onDelete }
  }
  /// The section's filters over the table, set before the view loads; nil for a section without filters.
  var bar: PaneFilterBar?

  var selected: Row? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

  /// The order the header shows: a column's id as the key, and its direction.
  var order: NSSortDescriptor? { table.sortDescriptors.first }

  /// The line over an empty table.
  var emptyText: String {
    get { empty.stringValue }
    set { empty.stringValue = newValue }
  }

  /// `order` is the header's first order, before any click; `typeSelect` is what typing a row's first letters matches.
  init(_ columns: [PaneColumn<Row>], autosaveName: String, label: String, empty: String, order: NSSortDescriptor? = nil, id: @escaping (Row) -> AnyHashable, typeSelect: @escaping (Row) -> String) {
    self.empty = NSTextField(labelWithString: empty)
    self.columns = Dictionary(columns.map { ($0.id, $0) }) { first, _ in first }
    self.id = id
    self.typeSelect = typeSelect
    super.init(nibName: nil, bundle: nil)

    for column in columns {
      let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.id))
      tableColumn.title = column.title
      tableColumn.headerToolTip = column.headerTip
      tableColumn.minWidth = column.minimum ?? column.width
      // A filling column starts narrow and takes the pane's spare width: a table wider than its pane at first layout never fits it again.
      tableColumn.width = column.fills ? tableColumn.minWidth : column.width
      tableColumn.resizingMask = column.fills ? [.autoresizingMask, .userResizingMask] : .userResizingMask
      tableColumn.sortDescriptorPrototype = column.sortsAscending.map { NSSortDescriptor(key: column.id, ascending: $0) }
      table.addTableColumn(tableColumn)
    }

    // Before the delegate, which would take this for a header click.
    table.sortDescriptors = order.map { [$0] } ?? []
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.autosaveName = autosaveName
    table.autosaveTableColumns = true
    table.style = .inset
    table.usesAlternatingRowBackgroundColors = true
    table.rowHeight = 26
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(label)
    table.menu = NSMenu()
    table.menu?.delegate = self
    table.target = self
    table.doubleAction = #selector(openClicked(_:))
    table.onReturn = { [unowned self] in selected.map(onOpen) }
    table.registerForDraggedTypes([paneRowType])
    self.empty.font = .preferredFont(forTextStyle: .title3)
    self.empty.textColor = .secondaryLabelColor
    self.empty.isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PaneTable is built in code") }

  override func loadView() {
    let scroll = NSScrollView()
    let container = NSView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true

    for shown in [scroll, empty] {
      shown.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(shown)
    }

    var top = scroll.topAnchor.constraint(equalTo: container.topAnchor)

    // The bar sits under the toolbar, and the table under the bar.
    if let bar {
      addChild(bar)
      bar.view.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(bar.view)
      top = scroll.topAnchor.constraint(equalTo: bar.view.bottomAnchor)
      NSLayoutConstraint.activate([
        bar.view.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
        bar.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        bar.view.trailingAnchor.constraint(equalTo: container.trailingAnchor)
      ])
    }

    NSLayoutConstraint.activate([
      top,
      scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      empty.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: container.centerYAnchor)
    ])
    view = container
  }

  /// Lists `rows`, keeping the selected row selected while it lists. The same rows show their values again in place. A row Back or
  /// Forward asked for is looked for in these rows only, so one that is gone is not selected later.
  func show(_ rows: [Row]) {
    let kept = wanted ?? selected.map(id)
    wanted = nil
    let isSame = rows.map(id) == self.rows.map(id)
    self.rows = rows
    empty.isHidden = !rows.isEmpty
    guard !isSame else { return refreshCells() }

    isReloading = true
    table.reloadData()
    let index = rows.firstIndex { id($0) == kept }
    table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)

    if let index { table.scrollRowToVisible(index) }

    isReloading = false

    if selected.map(id) != kept { onSelect() }
  }

  var selectedId: AnyHashable? { selected.map(id) }

  /// Selects the row with `wantedId`, or none for nil; a row not listed yet is selected once it lists.
  func select(id wantedId: AnyHashable?) {
    wanted = nil
    let index = wantedId.flatMap { wantedId in rows.firstIndex { id($0) == wantedId } }

    if wantedId != nil, index == nil { wanted = wantedId }

    table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)

    if let index { table.scrollRowToVisible(index) }
  }

  /// Shows only the columns whose ids `shown` holds, for a pane that lays out the same rows more than one way.
  func showColumns(_ shown: Set<String>) {
    for column in table.tableColumns { column.isHidden = !shown.contains(column.identifier.rawValue) }

    // A hidden column's width goes to the filling column, so it starts narrow again and takes only the pane's spare width.
    for column in table.tableColumns where column.resizingMask.contains(.autoresizingMask) { column.width = column.minWidth }

    table.sizeToFit()
  }

  /// Shows the rows on screen as they read now, as when their times are relative to it.
  func refreshCells() {
    let visible = table.rows(in: table.visibleRect)

    for row in (visible.lowerBound..<visible.upperBound).clamped(to: rows.indices) {
      for (index, tableColumn) in table.tableColumns.enumerated() {
        guard let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? NSTableCellView, let column = columns[tableColumn.identifier.rawValue] else { continue }

        column.show(cell, rows[row])
      }
    }
  }

  /// Shows again the cells of the rows `changes` picks, in the columns with `columnIds`.
  func reload(rowsWhere changes: (Row) -> Bool, columnIds: [String]) {
    let indexes = IndexSet(rows.indices.filter { changes(rows[$0]) })
    table.reloadData(forRowIndexes: indexes, columnIndexes: IndexSet(columnIds.map { table.column(withIdentifier: NSUserInterfaceItemIdentifier($0)) }.filter { $0 >= 0 }))
  }

  @objc private func toggleClicked(_ sender: NSButton) {
    let row = table.row(for: sender)

    if rows.indices.contains(row) { onToggle?(rows[row]) }
  }

  @objc private func openClicked(_ sender: Any?) {
    if rows.indices.contains(table.clickedRow) { onOpen(rows[table.clickedRow]) }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard rows.indices.contains(table.clickedRow) else { return menu.removeAllItems() }

    menu.items = menuItems(rows[table.clickedRow])
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let identifier = tableColumn?.identifier, let column = columns[identifier.rawValue], rows.indices.contains(row) else { return nil }

    let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView ?? {
      let made = column.makeCell()
      made.identifier = identifier
      (made as? CheckCellView)?.box.target = self
      (made as? CheckCellView)?.box.action = #selector(toggleClicked(_:))
      return made
    }()
    column.show(cell, rows[row])
    return cell
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
    rows.indices.contains(row) ? typeSelect(rows[row]) : nil
  }

  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
    guard onMove != nil else { return nil }

    let item = NSPasteboardItem()
    item.setString(String(row), forType: paneRowType)
    return item
  }

  /// A row drops between two rows of its own table, never on one.
  func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
    guard onMove != nil, dropOperation == .above, info.draggingSource as? NSTableView === table else { return [] }

    return .move
  }

  func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
    var offsets = IndexSet()

    info.enumerateDraggingItems(options: [], for: tableView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
      if let offset = (item.item as? NSPasteboardItem)?.string(forType: paneRowType).flatMap(Int.init) { offsets.insert(offset) }
    }

    guard let onMove, !offsets.isEmpty else { return false }

    onMove(offsets, row)
    return true
  }

  func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
    guard !isReloading else { return }

    onSort()
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading else { return }

    if selected != nil { wanted = nil }

    onSelect()
  }
}

extension NSSplitViewController {
  /// Stacks a section pane's `list` over `detail`, which keeps their divider where it was left under `autosaveName`.
  func stack(_ list: NSViewController, over detail: NSViewController, autosaveName: String) {
    let listItem = NSSplitViewItem(viewController: list)
    let detailItem = NSSplitViewItem(viewController: detail)
    splitView.isVertical = false
    splitView.dividerStyle = .thin
    listItem.minimumThickness = 120
    detailItem.minimumThickness = 160
    addSplitViewItem(listItem)
    addSplitViewItem(detailItem)
    splitView.autosaveName = autosaveName
  }
}
