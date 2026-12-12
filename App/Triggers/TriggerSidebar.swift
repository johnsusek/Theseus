import AppKit
import TheseusUI
import Triggers

/// A project window's triggers list: each trigger file with its state and its latest runs under it, or a line saying there are none.
/// A click on a trigger shows its file; a click on a run opens the run's session.
final class TriggerSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
  var onTrigger: (TriggerItem) -> Void = { _ in }
  var onRun: (TriggerRun) -> Void = { _ in }
  weak var commandTarget: AnyObject?
  /// Text from the filter field; only triggers whose name contains it list.
  var query = "" {
    didSet { if query != oldValue { show(all, agentOn: agentOn) } }
  }
  let outline = NSOutlineView()
  private let empty = NSTextField(labelWithString: String(localized: .triggersEmpty))
  private var all: [TriggerItem] = []
  private var listed: [TriggerItem] = []
  private var agentOn = true
  private var rows: [TriggerRow] = []
  private var triggerRows: [String: TriggerRow] = [:]
  private var runRows: [UUID: TriggerRunRow] = [:]
  /// Triggers whose runs the user opened; the rest stay closed.
  private var expanded: Set<String> = []
  private var isReloading = false
  /// The filter text the rows were last built for.
  private var builtQuery = ""

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("trigger"))
    column.resizingMask = .autoresizingMask
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.style = .sourceList
    outline.backgroundColor = .clear
    outline.rowSizeStyle = .default
    outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    outline.dataSource = self
    outline.delegate = self
    outline.target = self
    outline.action = #selector(clickRow(_:))
    outline.setAccessibilityLabel(String(localized: .sidebarTriggers))
    outline.menu = NSMenu()
    outline.menu?.delegate = self

    let scroll = NSScrollView()
    scroll.documentView = outline
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    empty.isHidden = true

    let root = NSView()

    for view in [scroll, empty] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: root.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = root
  }

  /// Lists the `items` the filter text matches. The rows are rebuilt only when a trigger or the agent changes; otherwise the visible
  /// triggers refresh in place, so their next run times follow the clock.
  func show(_ items: [TriggerItem], agentOn: Bool) {
    loadViewIfNeeded()
    all = items
    let listed = query.isEmpty ? items : items.filter { $0.name.localizedStandardContains(query) }
    empty.isHidden = !items.isEmpty

    guard listed != self.listed || agentOn != self.agentOn else { return refreshCells() }

    let selected = outline.selectedRow < 0 ? nil : outline.item(atRow: outline.selectedRow) as AnyObject?
    // A trigger added, removed or run animates; a new filter or the agent turning on or off rebuilds the rows at once.
    let animates = !rows.isEmpty && agentOn == self.agentOn && query == builtQuery
    let oldRows = rows
    let oldRuns = Dictionary(uniqueKeysWithValues: rows.map { (ObjectIdentifier($0), runChildren($0) as [AnyObject]) })
    let newRows = listed.map { item in
      let row = triggerRows[item.path] ?? TriggerRow(item)
      triggerRows[item.path] = row
      return row
    }
    self.listed = listed
    self.agentOn = agentOn
    builtQuery = query
    isReloading = true
    // The rows' items change inside the update, so the runs counted before it are the old ones.
    let update = { [unowned self] in
      for (row, item) in zip(newRows, listed) { row.item = item }
      rows = newRows
    }

    if animates {
      outline.animateChildren(of: nil, oldChildren: { ($0 as? TriggerRow).map { oldRuns[ObjectIdentifier($0)] ?? [] } ?? oldRows }, newChildren: { [unowned self] in ($0 as? TriggerRow).map(runChildren) ?? rows }, update: update)
      refreshCells()
    } else {
      update()
      outline.reloadData()
    }

    for row in rows where expanded.contains(row.item.path) { outline.expandItem(row) }

    isReloading = false
    let row = selected.map { outline.row(forItem: $0) } ?? -1

    guard row >= 0 else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([row], byExtendingSelection: false)
  }

  /// Shows the visible triggers' current state in their cells.
  private func refreshCells() {
    for row in 0..<outline.numberOfRows {
      guard let trigger = outline.item(atRow: row) as? TriggerRow else { continue }

      (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? TriggerCell)?.show(trigger.item, agentOn: agentOn)
    }
  }

  func select(_ path: String) {
    guard let row = rows.first(where: { $0.item.path == path }).map({ outline.row(forItem: $0) }), row >= 0 else { return }

    outline.selectRowIndexes([row], byExtendingSelection: false)
    outline.scrollRowToVisible(row)
  }

  @objc private func clickRow(_ sender: Any?) {
    let row = outline.clickedRow

    guard row >= 0 else { return }

    if let trigger = outline.item(atRow: row) as? TriggerRow { return onTrigger(trigger.item) }

    if let run = outline.item(atRow: row) as? TriggerRunRow { onRun(run.run) }
  }

  /// Approve or Revoke, Pause, Run Now and Show File for a trigger, and the switch that pauses every trigger.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let row = outline.clickedRow

    guard row >= 0, let item = (outline.item(atRow: row) as? TriggerRow)?.item else { return }

    let isApproved = item.state == .approved || item.state == .paused
    var entries: [(LocalizedStringResource, Selector)] = [(isApproved ? .triggerMenuRevoke : .triggerMenuApprove, isApproved ? #selector(ProjectWindowController.revokeTrigger(_:)) : #selector(ProjectWindowController.approveTrigger(_:)))]

    if item.state.canRun {
      entries.append((item.state == .paused ? .triggerMenuResume : .triggerMenuPause, #selector(ProjectWindowController.toggleTriggerPaused(_:))))
      entries.append((.triggerMenuRunNow, #selector(ProjectWindowController.runTriggerNow(_:))))
    }

    entries.append((.triggerMenuShowFile, #selector(ProjectWindowController.showTriggerFile(_:))))

    for (title, action) in entries {
      let menuItem = menu.addItem(withTitle: String(localized: title), action: action, keyEquivalent: "")
      menuItem.target = commandTarget
      menuItem.representedObject = item.path
    }

    menu.addItem(.separator())
    menu.addItem(withTitle: String(localized: .menuProjectPauseAllTriggers), action: #selector(AppDelegate.togglePauseAllTriggers(_:)), keyEquivalent: "")
  }

  /// A trigger's latest runs, newest first.
  private func runChildren(_ row: TriggerRow) -> [TriggerRunRow] {
    row.item.runs.prefix(20).map { run in
      let child = runRows[run.id] ?? TriggerRunRow(run)
      child.run = run
      runRows[run.id] = child
      return child
    }
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let trigger = item as? TriggerRow else { return item == nil ? rows.count : 0 }

    return runChildren(trigger).count
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let trigger = item as? TriggerRow else { return rows[index] }

    return runChildren(trigger)[index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? TriggerRow).map { !$0.item.runs.isEmpty } ?? false }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    let height = sidebarMetrics(outlineView.effectiveRowSizeStyle).rowHeight
    return item is TriggerRow ? height + 12 : height
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let trigger = item as? TriggerRow {
      let cell = outlineView.makeView(withIdentifier: TriggerCell.identifier, owner: nil) as? TriggerCell ?? TriggerCell()
      cell.show(trigger.item, agentOn: agentOn)
      return cell
    }

    guard let run = item as? TriggerRunRow else { return nil }

    let cell = outlineView.makeView(withIdentifier: TriggerRunCell.identifier, owner: nil) as? TriggerRunCell ?? TriggerRunCell()
    cell.show(run.run)
    return cell
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading, let trigger = notification.userInfo?["NSObject"] as? TriggerRow else { return }

    expanded.insert(trigger.item.path)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading, let trigger = notification.userInfo?["NSObject"] as? TriggerRow else { return }

    expanded.remove(trigger.item.path)
  }
}
