import AppKit
import TheseusCore
import TheseusUI

extension ArtifactColumn {
  var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

  var title: String {
    switch self {
    case .name: String(localized: .projectsArtifactsColumnName)
    case .project: String(localized: .projectsColumnProject)
    case .kind: String(localized: .projectsArtifactsColumnKind)
    case .updated: String(localized: .projectsColumnUpdated)
    }
  }

  /// The width a column starts at and its narrowest; Name and Project widen to fill the table.
  var width: (start: Double, minimum: Double, fills: Bool) {
    switch self {
    case .name: (300, 200, true)
    case .project: (220, 100, true)
    case .kind: (60, 60, false)
    case .updated: (80, 80, false)
    }
  }
}

extension ListedArtifact {
  var kindTitle: String { artifact.isNative ? String(localized: .projectsArtifactsKindApp) : String(localized: .projectsArtifactsKindPage) }
}

/// The Artifacts pane's table: an artifact per row with its project, kind and when its folder last changed, matching the toolbar
/// field's text, in the order a header click picks.
final class ArtifactsTable: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
  private static let orderKey = "ProjectsArtifactsOrder"
  private let table = ListTableView()
  private let empty = NSTextField(labelWithString: String(localized: .artifactsEmpty))
  private var all: [ListedArtifact] = []
  private var updated: [String: Date] = [:]
  private var rows: [ListedArtifact] = []
  private var order: ArtifactOrder = storedSetting(orderKey) ?? ArtifactOrder()
  private var isReloading = false
  /// The selection changed, or the selected artifact did.
  var onSelect: (ListedArtifact?) -> Void = { _ in }
  /// A double-click, Return or Open on an artifact.
  var onOpen: (ListedArtifact) -> Void = { _ in }
  /// The toolbar field's text; only artifacts whose name or project contains it list.
  var query = "" {
    didSet { if query != oldValue { relist() } }
  }

  var selected: ListedArtifact? { table.selectedRow >= 0 && table.selectedRow < rows.count ? rows[table.selectedRow] : nil }

  override func loadView() {
    for column in ArtifactColumn.allCases {
      let tableColumn = NSTableColumn(identifier: column.identifier)
      tableColumn.title = column.title
      tableColumn.minWidth = column.width.minimum
      tableColumn.width = column.width.start
      tableColumn.resizingMask = column.width.fills ? [.autoresizingMask, .userResizingMask] : .userResizingMask
      tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column.startsAscending)
      table.addTableColumn(tableColumn)
    }

    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.autosaveName = "ProjectsArtifacts"
    table.autosaveTableColumns = true
    table.style = .inset
    table.usesAlternatingRowBackgroundColors = true
    table.rowHeight = 26
    // Before the delegate, which would take this for a header click.
    table.sortDescriptors = [NSSortDescriptor(key: order.column.rawValue, ascending: order.ascending)]
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .projectsSectionArtifacts))
    table.menu = NSMenu()
    table.menu?.delegate = self
    table.target = self
    table.doubleAction = #selector(openClicked(_:))
    table.onReturn = { [unowned self] in selected.map(onOpen) }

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
    relist()
  }

  /// Lists `all` with `updated`, when each folder last changed.
  func show(_ all: [ListedArtifact], updated: [String: Date]) {
    self.all = all
    self.updated = updated
    relist()
  }

  /// Shows the rows on screen with the clock's current relative times.
  func refreshCells() {
    let visible = table.rows(in: table.visibleRect)
    guard visible.length > 0 else { return }

    table.reloadData(forRowIndexes: IndexSet(integersIn: visible.lowerBound..<visible.upperBound), columnIndexes: IndexSet(integer: table.column(withIdentifier: ArtifactColumn.updated.identifier)))
  }

  /// Lists the artifacts the query keeps in the order, keeping the selected one selected while it lists.
  private func relist() {
    guard isViewLoaded else { return }

    let selectedKey = selected?.key
    rows = artifactRows(all, matching: query, order: order, updated: updated)
    isReloading = true
    table.reloadData()

    let index = selectedKey.flatMap { key in rows.firstIndex { $0.key == key } }
    table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
    isReloading = false
    empty.isHidden = !rows.isEmpty
    onSelect(selected)
  }

  @objc private func openClicked(_ sender: Any?) {
    guard table.clickedRow >= 0, table.clickedRow < rows.count else { return }

    onOpen(rows[table.clickedRow])
  }

  // MARK: Menu

  /// A row's menu acts on the row clicked, selected or not.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    guard table.clickedRow >= 0, table.clickedRow < rows.count else { return }

    let listed = rows[table.clickedRow]
    let open = NSMenuItem(title: String(localized: .projectsArtifactsOpen), action: #selector(openItem(_:)), keyEquivalent: "")
    let reveal = NSMenuItem(title: String(localized: .changesReveal), action: #selector(revealItem(_:)), keyEquivalent: "")

    for item in [open, reveal] {
      item.target = self
      item.representedObject = listed
    }

    menu.items = [open, .separator(), reveal]
  }

  @objc private func openItem(_ sender: NSMenuItem) {
    guard let listed = sender.representedObject as? ListedArtifact else { return }

    onOpen(listed)
  }

  @objc private func revealItem(_ sender: NSMenuItem) {
    guard let listed = sender.representedObject as? ListedArtifact else { return }

    NSWorkspace.shared.activateFileViewerSelecting([listed.folder])
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let tableColumn, let column = ArtifactColumn(rawValue: tableColumn.identifier.rawValue), row < rows.count else { return nil }

    let listed = rows[row]
    let view = tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) ?? {
      let cell: NSTableCellView = column == .name ? NameCellView() : TextCellView()
      cell.identifier = tableColumn.identifier
      return cell
    }()

    switch column {
    case .name: (view as? NameCellView)?.show(title: listed.name, mark: Mark(symbol: listed.artifact.isNative ? "app.dashed" : "doc.richtext", label: listed.kindTitle))
    case .project: (view as? TextCellView)?.show(listed.projectName ?? String(localized: .projectsArtifactsLibrary), tip: ((listed.projectPath ?? listed.folder).path as NSString).abbreviatingWithTildeInPath)
    case .kind: (view as? TextCellView)?.show(listed.kindTitle)
    case .updated: (view as? TextCellView)?.show(updated[listed.key].map { updatedText($0, now: .now) } ?? "")
    }

    return view
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
    guard tableColumn?.identifier == ArtifactColumn.name.identifier, row < rows.count else { return nil }

    return rows[row].name
  }

  func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
    guard !isReloading, let descriptor = tableView.sortDescriptors.first, let column = descriptor.key.flatMap(ArtifactColumn.init) else { return }

    order = ArtifactOrder(column: column, ascending: descriptor.ascending)
    storeSetting(order, Self.orderKey)
    relist()
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading else { return }

    onSelect(selected)
  }
}
