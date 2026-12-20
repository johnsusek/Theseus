import AppKit
import TheseusCore
import TheseusUI
import Triggers

/// A project window's triggers list: each trigger file with its state and its latest runs under it, or a line saying there are none.
/// Pinned triggers list first under their own header. A click on a trigger shows its file; a click on a run opens the run's session.
final class TriggerSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, LinkSource {
  let project: URL
  private let pins: LinkStore
  var onTrigger: (TriggerItem) -> Void = { _ in }
  var onRun: (TriggerRun) -> Void = { _ in }
  weak var commandTarget: AnyObject?
  /// Text from the filter field; only triggers whose name contains it list.
  var query = "" {
    didSet { if query != oldValue, isViewLoaded, !view.isHidden { show(all, agentOn: agentOn) } }
  }
  let outline = NSOutlineView()
  private let empty = NSTextField(labelWithString: String(localized: .triggersEmpty))
  private var all: [TriggerItem] = []
  private var listed: [TriggerItem] = []
  private var agentOn = true
  /// The pinned triggers' paths, in pin order.
  private var pinnedPaths: [String] = []
  private let pinnedHeader = SidebarHeader(String(localized: SidebarSection.pinnedTitle))
  private let triggersHeader = SidebarHeader(String(localized: .sidebarTriggers))
  /// Trigger rows, under headers while something is pinned.
  private var rows: [AnyObject] = []
  private var triggerRowsShown: [TriggerRow] { rows.compactMap { $0 as? TriggerRow } }
  private var triggerRows: [String: TriggerRow] = [:]
  private var runRows: [UUID: TriggerRunRow] = [:]
  /// Triggers whose runs the user opened; the rest stay closed.
  private var expanded: Set<String> = []
  private var isReloading = false
  /// The filter text the rows were last built for.
  private var builtQuery = ""

  init(project: URL, pins: LinkStore) {
    self.project = project
    self.pins = pins
    super.init(nibName: nil, bundle: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: LinkStore.pinsChanged, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(bookmarksChanged), name: LinkStore.bookmarksChanged, object: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TriggerSidebar is built in code") }

  @objc private func pinsChanged() {
    if isViewLoaded, !view.isHidden { show(all, agentOn: agentOn) }
  }

  @objc private func bookmarksChanged() {
    if isViewLoaded { refreshCells() }
  }

  var selectedLinks: [ItemLink] {
    outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? TriggerRow)?.item }.map { ItemLink(.trigger, project: project, key: $0.path, title: $0.name) }
  }

  override func loadView() {
    outline.configureSidebar(column: "trigger", for: self, label: String(localized: .sidebarTriggers))
    outline.backgroundColor = .clear
    outline.rowSizeStyle = .default
    outline.target = self
    outline.action = #selector(clickRow(_:))
    outline.menu = NSMenu()
    outline.menu?.delegate = self

    let scroll = outline.sidebarScrollView()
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
    all = items
    let listed = query.isEmpty ? items : items.filter { $0.name.localizedStandardContains(query) }
    let pinned = pins.pins(in: project).filter { $0.kind == .trigger }.map(\.key)
    empty.isHidden = !items.isEmpty

    guard listed != self.listed || agentOn != self.agentOn || pinned != pinnedPaths else { return refreshCells() }

    let selected = outline.selectedRow < 0 ? nil : outline.item(atRow: outline.selectedRow) as AnyObject?
    // A trigger added, removed, run or pinned animates; a new filter or the agent turning on or off rebuilds the rows at once.
    let animates = !rows.isEmpty && agentOn == self.agentOn && query == builtQuery
    let oldRows = rows
    let oldRuns = Dictionary(uniqueKeysWithValues: triggerRowsShown.map { (ObjectIdentifier($0), runChildren($0) as [AnyObject]) })
    let split = pinnedFirst(listed, pinned: pinned) { URL(filePath: $0.path).standardizedFileURL.path }
    let ordered = split.pinned + split.rest
    let objects = ordered.map { item in
      let row = triggerRows[item.path] ?? TriggerRow(item)
      triggerRows[item.path] = row
      return row
    }
    let pinnedCount = split.pinned.count
    let rest: [AnyObject] = objects.dropFirst(pinnedCount).map { $0 }
    let restHeader: [AnyObject] = rest.isEmpty ? [] : [triggersHeader]
    let newRows: [AnyObject] = pinnedCount == 0 ? objects : [pinnedHeader] + objects.prefix(pinnedCount).map { $0 as AnyObject } + restHeader + rest
    self.listed = listed
    self.agentOn = agentOn
    pinnedPaths = pinned
    builtQuery = query
    isReloading = true
    // The rows' items change inside the update, so the runs counted before it are the old ones.
    let update = { [unowned self] in
      for (row, item) in zip(objects, ordered) { row.item = item }
      rows = newRows
    }

    if animates {
      outline.animateChildren(of: nil, oldChildren: { item in
        guard let item else { return oldRows }

        return (item as? TriggerRow).map { oldRuns[ObjectIdentifier($0)] ?? [] } ?? []
      }, newChildren: { [unowned self] item in
        guard let item else { return rows }

        return (item as? TriggerRow).map(runChildren) ?? []
      }, update: update)
      refreshCells()
    } else {
      update()
      outline.reloadData()
    }

    let paths = Set(items.map(\.path))
    let runIds = Set(items.flatMap { $0.runs.prefix(20).map(\.id) })
    triggerRows = triggerRows.filter { paths.contains($0.key) }
    runRows = runRows.filter { runIds.contains($0.key) }

    for row in triggerRowsShown where expanded.contains(row.item.path) { outline.expandItem(row) }

    isReloading = false
    let row = selected.map { outline.row(forItem: $0) } ?? -1

    guard row >= 0 else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([row], byExtendingSelection: false)
  }

  /// Shows the visible triggers' current state in their cells.
  func refreshCells() {
    for row in 0..<outline.numberOfRows {
      guard let trigger = outline.item(atRow: row) as? TriggerRow else { continue }

      guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? TriggerCell else { continue }

      cell.show(trigger.item, agentOn: agentOn)
      cell.bookmark.isBookmarked = pins.isBookmarked(.trigger, project: project, key: trigger.item.path)
    }
  }

  func select(_ path: String) {
    guard let row = triggerRowsShown.first(where: { $0.item.path == path }).map({ outline.row(forItem: $0) }), row >= 0 else { return }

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

    let isApproved = item.state.canRun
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

    for linkItem in linkMenuItems([ItemLink(.trigger, project: project, key: item.path, title: item.name)], target: commandTarget) { menu.addItem(linkItem) }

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

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { !(outlineView.item(atRow: $0) is SidebarHeader) })
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    if item is SidebarHeader { return 26 }

    return item is TriggerRow ? outlineView.rowHeight + 12 : outlineView.rowHeight
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    if let trigger = item as? TriggerRow {
      let cell = outlineView.makeView(withIdentifier: TriggerCell.identifier, owner: nil) as? TriggerCell ?? TriggerCell()
      cell.show(trigger.item, agentOn: agentOn)
      cell.bookmark.isBookmarked = pins.isBookmarked(.trigger, project: project, key: trigger.item.path)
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
