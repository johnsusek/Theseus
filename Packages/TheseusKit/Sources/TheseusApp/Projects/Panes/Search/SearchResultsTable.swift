import AppKit
import ConversationKit
import TheseusCore
import TheseusUI

/// A row of the Search results: a kind's group, or one thing found under it.
@MainActor
enum SearchRow {
  /// `isExpanded` is nil for a group that lists everything it found with no button, else whether it lists everything now.
  case group(SearchKind, count: Int, isExpanded: Bool?)
  case item(SearchItem)

  var item: SearchItem? {
    guard case .item(let item) = self else { return nil }

    return item
  }
}

/// The Search row's results in one table: a group row per kind with its count, and Show All or Show Less where it holds more than it
/// lists, over the things of that kind under shared columns. Group rows take no selection; the arrows step over them. As icons, each
/// kind is a section of what it lists. A drag copies the things' files out.
final class SearchResultsTable: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, RowSelecting {
  private static let groupIdentifier = NSUserInterfaceItemIdentifier("group")
  private let table = ListTableView()
  private let scroll = NSScrollView()
  private let grid = RowGrid(label: String(localized: .projectsSectionSearch))
  private let empty = NSTextField(labelWithString: "")
  private(set) var rows: [SearchRow] = []
  /// The row Back or Forward asked for before it listed, selected by the next listing if it holds it.
  private var wanted: AnyHashable?
  private var isReloading = false
  /// The selected row changed to another.
  var onSelect: () -> Void = {}
  /// Return or a double-click on a row.
  var onOpen: (SearchItem) -> Void = { _ in }
  /// Show All or Show Less on a kind's group.
  var onExpand: (SearchKind) -> Void = { _ in }
  /// The context menu's items for the row clicked.
  var menuItems: (SearchItem) -> [NSMenuItem] = { _ in [] }
  /// A message's snippet with the words in bold, for the Details column.
  var snippet: (SearchHit) -> NSAttributedString = { _ in NSAttributedString() }
  /// The filters over the table, set before the view loads.
  var bar: PaneFilterBar?

  var showsIcons = false {
    didSet {
      guard showsIcons != oldValue else { return }

      // The selection as the view that showed holds it, since `selectedItems` already reads the other one.
      let ids = oldValue ? grid.selectedIds : table.selectedRowIndexes.filter(rows.indices.contains).compactMap { rows[$0].item.map { AnyHashable($0.id) } }
      loadViewIfNeeded()
      scroll.isHidden = showsIcons
      grid.scroll.isHidden = !showsIcons

      // The icon view leaves the table's cells alone while it shows.
      if showsIcons {
        showGrid()
      } else {
        table.reloadData()
      }

      select(ids)
      view.window?.makeFirstResponder(showsIcons ? grid.collection : table)
    }
  }

  /// The things selected, in the order they list.
  var selectedItems: [SearchItem] {
    if showsIcons {
      let ids = Set(grid.selectedIds)
      return rows.compactMap(\.item).filter { ids.contains(AnyHashable($0.id)) }
    }

    return table.selectedRowIndexes.filter(rows.indices.contains).compactMap { rows[$0].item }
  }

  /// The selected thing while only one is.
  var selected: SearchItem? {
    let shown = selectedItems
    return shown.count == 1 ? shown.first : nil
  }

  var emptyText: String {
    get { empty.stringValue }
    set { empty.stringValue = newValue }
  }

  init() {
    super.init(nibName: nil, bundle: nil)
    let columns: [(id: String, title: String, width: Double, fills: Bool)] = [
      ("name", String(localized: .projectsColumnName), 240, true),
      ("detail", String(localized: .projectsSearchColumnDetails), 260, true),
      ("project", String(localized: .projectsColumnProject), 110, false),
      ("date", String(localized: .projectsSearchColumnDate), 90, false)
    ]

    for column in columns {
      let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.id))
      tableColumn.title = column.title
      tableColumn.minWidth = min(column.width, 80)
      tableColumn.width = column.width
      tableColumn.resizingMask = column.fills ? [.autoresizingMask, .userResizingMask] : .userResizingMask
      table.addTableColumn(tableColumn)
    }

    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.autosaveName = "ProjectsSearchResults"
    table.autosaveTableColumns = true
    table.style = .inset
    table.rowHeight = 26
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .projectsSectionSearch))
    table.menu = NSMenu()
    table.menu?.delegate = self
    table.target = self
    table.doubleAction = #selector(openClicked(_:))
    table.onReturn = { [unowned self] in open(selectedItems) }
    table.allowsMultipleSelection = true
    table.dragsFromContent = true
    table.setDraggingSourceOperationMask(.copy, forLocal: false)
    table.setDraggingSourceOperationMask(.copy, forLocal: true)
    grid.scroll.isHidden = true
    grid.onSelect = { [unowned self] in onSelect() }
    grid.onOpen = { [unowned self] ids in open(rows.compactMap(\.item).filter { ids.contains(AnyHashable($0.id)) }) }
    grid.menuItems = { [unowned self] ids in rows.compactMap(\.item).first { AnyHashable($0.id) == ids.first }.map(menuItems) ?? [] }
    empty.font = .preferredFont(forTextStyle: .title3)
    empty.textColor = .secondaryLabelColor
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SearchResultsTable is built in code") }

  override func loadView() {
    let container = NSView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true

    for shown in [scroll, grid.scroll, empty] {
      shown.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(shown)
    }

    var top = scroll.topAnchor.constraint(equalTo: container.topAnchor)
    var gridTop = grid.scroll.topAnchor.constraint(equalTo: container.topAnchor)

    if let bar {
      addChild(bar)
      bar.view.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(bar.view)
      top = scroll.topAnchor.constraint(equalTo: bar.view.bottomAnchor)
      gridTop = grid.scroll.topAnchor.constraint(equalTo: bar.view.bottomAnchor)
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
      gridTop,
      grid.scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      grid.scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      grid.scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      empty.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: container.centerYAnchor)
    ])
    view = container
  }

  /// Lists `rows`, keeping the selected thing selected while it lists.
  func show(_ rows: [SearchRow]) {
    loadViewIfNeeded()
    let kept = wanted.map { [$0] } ?? selectedItems.map { AnyHashable($0.id) }
    wanted = nil
    self.rows = rows
    empty.isHidden = !rows.isEmpty
    isReloading = true
    table.reloadData()

    if showsIcons { showGrid() }

    select(kept)
    isReloading = false

    if Set(selectedItems.map { AnyHashable($0.id) }) != Set(kept) { onSelect() }
  }

  /// Shows the things as icons, a section per kind.
  private func showGrid() {
    var sections: [(title: String?, items: [GridItem])] = []

    for row in rows {
      switch row {
      case .group(let kind, _, _): sections.append((kind.title, []))
      case .item(let item):
        if sections.isEmpty { sections.append((nil, [])) }

        sections[sections.count - 1].items.append(GridItem(id: AnyHashable(item.id), name: item.name, icon: item.icon, file: item.file))
      }
    }

    grid.show(sections)
  }

  /// Selects the things with `ids` in the view showing, and scrolls to the first.
  private func select(_ ids: [AnyHashable]) {
    guard !showsIcons else { return grid.select(ids) }

    let indexes = IndexSet(rows.indices.filter { index in rows[index].item.map { ids.contains(AnyHashable($0.id)) } == true })
    table.selectRowIndexes(indexes, byExtendingSelection: false)

    if let first = indexes.first { table.scrollRowToVisible(first) }
  }

  /// Opens each of `opened`, read before any opens, since opening one can list the rows again.
  private func open(_ opened: [SearchItem]) {
    for item in opened { onOpen(item) }
  }

  /// Draws the Details cells of the messages `changes` picks again, as when their snippets arrive.
  func reloadSnippets(where changes: (SearchHit) -> Bool) {
    let indexes = IndexSet(rows.indices.filter { index in
      guard case .item(.message(let hit)) = rows[index] else { return false }

      return changes(hit)
    })
    table.reloadData(forRowIndexes: indexes, columnIndexes: IndexSet(integer: table.column(withIdentifier: NSUserInterfaceItemIdentifier("detail"))))
  }

  var selectedId: AnyHashable? { selected.map { AnyHashable($0.id) } }

  func select(id wantedId: AnyHashable?) {
    wanted = nil

    if let wantedId, !rows.contains(where: { $0.item.map { AnyHashable($0.id) } == wantedId }) { wanted = wantedId }

    select(wantedId.map { [$0] } ?? [])

    // The table reports its own selection; the icon view reports only the user's.
    if showsIcons { onSelect() }
  }

  @objc private func openClicked(_ sender: Any?) {
    let row = table.clickedRow
    guard rows.indices.contains(row), let item = rows[row].item else { return }

    open(table.isRowSelected(row) ? selectedItems : [item])
  }

  /// A thing carries its file.
  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
    rows.indices.contains(row) ? rows[row].item?.file.map { $0 as NSURL } : nil
  }

  @objc private func expandClicked(_ sender: NSButton) {
    let row = table.row(for: sender)
    guard rows.indices.contains(row), case .group(let kind, _, _) = rows[row] else { return }

    onExpand(kind)
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard rows.indices.contains(table.clickedRow), let item = rows[table.clickedRow].item else { return menu.removeAllItems() }

    menu.items = menuItems(item)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].item == nil }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    switch rows[row] {
    case .group(let kind, let count, let isExpanded):
      let cell = tableView.makeView(withIdentifier: Self.groupIdentifier, owner: self) as? SearchGroupCell ?? {
        let made = SearchGroupCell()
        made.identifier = Self.groupIdentifier
        made.button.target = self
        made.button.action = #selector(expandClicked(_:))
        return made
      }()
      cell.show(kind.title, count: count, isExpanded: isExpanded)
      return cell
    case .item(let item):
      guard let identifier = tableColumn?.identifier else { return nil }

      return cell(identifier, in: tableView, for: item)
    }
  }

  private func cell(_ identifier: NSUserInterfaceItemIdentifier, in tableView: NSTableView, for item: SearchItem) -> NSView? {
    let reused = tableView.makeView(withIdentifier: identifier, owner: self)

    switch identifier.rawValue {
    case "name":
      let cell = reused as? NameCellView ?? NameCellView()
      cell.identifier = identifier
      cell.show(title: item.name, mark: item.mark)
      return cell
    case "detail":
      let cell = reused as? SearchResultCell ?? SearchResultCell(identifier)
      var text = SearchTexts.emphasized(item.detail, matches: [], size: NSFont.systemFontSize, color: .secondaryLabelColor)

      if case .message(let hit) = item { text = snippet(hit) }

      cell.show(icon: nil, title: text, detail: "")
      return cell
    case "project":
      let cell = reused as? TextCellView ?? TextCellView()
      cell.identifier = identifier
      cell.show(item.projectName, tip: (item.projectPath as NSString).abbreviatingWithTildeInPath)
      return cell
    default:
      let cell = reused as? TextCellView ?? {
        let made = TextCellView()
        made.textField?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        return made
      }()
      cell.identifier = identifier
      cell.show(item.date.map { updatedText($0, now: .now) } ?? "")
      return cell
    }
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { rows[row].item?.name }

  /// A selection across groups leaves their rows out. A click on a group row keeps the selection. An arrow that lands on one goes on
  /// to the thing past it, or stays where it was at the top.
  func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
    let things = proposed.filteredIndexSet { rows[$0].item != nil }

    if proposed.count > 1, !things.isEmpty { return things }

    guard let index = proposed.first, rows[index].item == nil else { return proposed }

    guard NSApp.currentEvent?.type == .keyDown else { return tableView.selectedRowIndexes }

    let next = index < tableView.selectedRow ? index - 1 : index + 1
    return rows.indices.contains(next) && rows[next].item != nil ? IndexSet(integer: next) : tableView.selectedRowIndexes
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading else { return }

    if !selectedItems.isEmpty { wanted = nil }

    onSelect()
  }
}

/// A kind's group row: its name, how many it found, and Show All or Show Less when it found more than it lists at first.
private final class SearchGroupCell: NSTableCellView {
  private let title = NSTextField(labelWithString: "")
  private let count = NSTextField(labelWithString: "")
  let button = NSButton(title: "", target: nil, action: nil)

  init() {
    super.init(frame: .zero)
    let stack = NSStackView(views: [title, count, NSView(), button])
    title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
    count.textColor = .secondaryLabelColor
    count.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    button.bezelStyle = .accessoryBarAction
    button.controlSize = .small
    button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SearchGroupCell is built in code") }

  func show(_ name: String, count found: Int, isExpanded: Bool?) {
    title.stringValue = name
    count.stringValue = found.formatted()
    button.isHidden = isExpanded == nil
    button.title = String(localized: isExpanded == true ? .projectsSearchShowLess : .projectsSearchShowAll)
  }
}
