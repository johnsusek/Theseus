import AppKit
import TheseusCore
import Triggers

/// A trigger file of one project as the Triggers pane lists it, read when the row is made.
struct ProjectsTrigger {
  let project: URL
  let projectName: String
  let item: TriggerItem
  let agentOn: Bool

  var id: String { item.path }
  /// The conversation of the newest run that started one.
  var latestSession: String? { item.runs.first { $0.session != nil }?.session }
}

/// The Triggers table's columns, in their first order. The raw value is the column identifier.
@MainActor
private enum TriggerColumn: String, CaseIterable {
  case name, project, status, lastRun

  var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

  var title: String {
    switch self {
    case .name: String(localized: .projectsColumnName)
    case .project: String(localized: .projectsColumnProject)
    case .status: String(localized: .projectsColumnStatus)
    case .lastRun: String(localized: .projectsColumnLastRun)
    }
  }

  /// The narrowest width, which a column starts at; the table then widens Name and Status to fill itself.
  var width: (minimum: Double, fills: Bool) {
    switch self {
    case .name: (200, true)
    case .project: (100, false)
    case .status: (120, true)
    case .lastRun: (80, false)
    }
  }

  func makeCell() -> NSView { self == .name ? NameCellView() : TextCellView() }

  /// Status says what the trigger waits for or why it can't run, as the project's Triggers list does.
  func configure(_ view: NSView, _ trigger: ProjectsTrigger) {
    let item = trigger.item

    switch self {
    case .name: (view as? NameCellView)?.show(title: item.name, mark: item.mark(agentOn: trigger.agentOn))
    case .project: (view as? TextCellView)?.show(trigger.projectName, tip: (trigger.project.path as NSString).abbreviatingWithTildeInPath)
    case .status:
      let text = triggerStateText(item, agentOn: trigger.agentOn)
      (view as? TextCellView)?.show(text, tip: text)
    case .lastRun:
      let run = item.runs.first
      let tip = run.map { String(localized: .triggerRunRow(outcome: $0.outcome.title, time: $0.started.formatted(date: .abbreviated, time: .shortened))) }
      (view as? TextCellView)?.show(run.map { updatedText($0.started, now: .now) } ?? String(localized: .projectsTriggersNever), tip: tip)
    }
  }
}

/// The Triggers pane's table: a row per trigger with its event, its project, its state and when it last ran.
final class TriggerTable: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
  private let table = NSTableView()
  private let empty = NSTextField(labelWithString: String(localized: .triggersEmpty))
  private(set) var rows: [ProjectsTrigger] = []
  /// The selection changed.
  var onSelect: () -> Void = {}
  /// A double-click or Return on a row.
  var onOpen: (ProjectsTrigger) -> Void = { _ in }
  /// The context menu's items for the row clicked.
  var menuItems: (ProjectsTrigger) -> [NSMenuItem] = { _ in [] }

  var selected: ProjectsTrigger? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

  override func loadView() {
    for column in TriggerColumn.allCases {
      let tableColumn = NSTableColumn(identifier: column.identifier)
      tableColumn.title = column.title
      tableColumn.minWidth = column.width.minimum
      tableColumn.width = column.width.minimum
      tableColumn.resizingMask = column.width.fills ? [.autoresizingMask, .userResizingMask] : .userResizingMask
      table.addTableColumn(tableColumn)
    }

    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.autosaveName = "ProjectsTriggers"
    table.autosaveTableColumns = true
    table.style = .inset
    table.usesAlternatingRowBackgroundColors = true
    table.rowHeight = 26
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .projectsSectionTriggers))
    table.menu = NSMenu()
    table.menu?.delegate = self
    table.target = self
    table.doubleAction = #selector(openClicked(_:))

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    empty.font = .preferredFont(forTextStyle: .title3)
    empty.textColor = .secondaryLabelColor
    empty.isHidden = true

    let container = NSView()

    for view in [scroll, empty] {
      view.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(view)
    }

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

  /// Lists `rows`, keeping the selected trigger selected while it lists. The same triggers refresh their cells in place.
  func show(_ rows: [ProjectsTrigger]) {
    loadViewIfNeeded()
    let selectedId = selected?.id
    let isSame = rows.map(\.id) == self.rows.map(\.id)
    self.rows = rows
    empty.isHidden = !rows.isEmpty

    guard !isSame else { return refreshCells() }

    table.reloadData()
    let index = rows.firstIndex { $0.id == selectedId }
    table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
  }

  /// Shows the rows on screen as they read now, since their times are relative to it.
  func refreshCells() {
    let visible = table.rows(in: table.visibleRect)

    for row in (visible.lowerBound..<visible.upperBound).clamped(to: rows.indices) {
      for (index, column) in table.tableColumns.enumerated() {
        guard let view = table.view(atColumn: index, row: row, makeIfNecessary: false), let kind = TriggerColumn(rawValue: column.identifier.rawValue) else { continue }

        kind.configure(view, rows[row])
      }
    }
  }

  @objc private func openClicked(_ sender: Any?) {
    if rows.indices.contains(table.clickedRow) { onOpen(rows[table.clickedRow]) }
  }

  override func keyDown(with event: NSEvent) {
    guard event.specialKey == .carriageReturn || event.specialKey == .enter, let selected else { return super.keyDown(with: event) }

    onOpen(selected)
  }

  /// A right-click acts on the row clicked, selected or not.
  func menuNeedsUpdate(_ menu: NSMenu) {
    guard rows.indices.contains(table.clickedRow) else { return menu.removeAllItems() }

    menu.items = menuItems(rows[table.clickedRow])
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let tableColumn, let column = TriggerColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }

    let view = tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) ?? {
      let cell = column.makeCell()
      cell.identifier = tableColumn.identifier
      return cell
    }()
    column.configure(view, rows[row])
    return view
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
    tableColumn?.identifier == TriggerColumn.name.identifier ? rows[row].item.name : nil
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    onSelect()
  }
}
