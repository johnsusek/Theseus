import AppKit
import TheseusCore

/// A server's or task's sidebar row. One object per name, so the outline sees the same item across reloads.
private final class ServerItem {
  var row: ServerListRow

  init(_ row: ServerListRow) { self.row = row }
}

/// The sidebar's servers list: a plain source list of the launch.json servers, then the tasks.json tasks under their own header, a line
/// saying there are none, or a button that says why a file can't be read. A double-click or Return opens a running server's page and
/// starts anything else; the context menu has the rest.
final class ServerSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
  let outline = ReturnOutlineView()
  private unowned let servers: WindowServers
  private let empty = NSTextField(labelWithString: String(localized: .serverNone))
  private let problem = NSButton(title: String(localized: .serverProblemMenu), target: nil, action: nil)
  private let serversHeader = SidebarHeader(String(localized: .sidebarServers))
  private let tasksHeader = SidebarHeader(String(localized: .serverTasks))
  /// Headers and server rows, or only rows when there are no tasks.
  private var top: [AnyObject] = []
  private var nested: [ObjectIdentifier: [ServerItem]] = [:]
  private var items: [String: ServerItem] = [:]
  private var shown: [ServerListRow] = []

  init(servers: WindowServers) {
    self.servers = servers
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ServerSidebar is built in code") }

  override func loadView() {
    let root = NSView()
    let menu = NSMenu()
    let scroll = outline.sidebarScrollView()

    outline.configureSidebar(column: "server", for: self, label: String(localized: .sidebarServers))
    outline.backgroundColor = .clear
    outline.target = self
    outline.doubleAction = #selector(activateClicked)
    outline.onReturn = { [unowned self] in
      if let item = selectedItem { activate(item.row) }
    }
    menu.delegate = self
    outline.menu = menu
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    problem.target = servers
    problem.action = #selector(WindowServers.showLaunchFileProblem(_:))
    problem.bezelStyle = .push

    for view in [scroll, empty, problem] {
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
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      problem.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      problem.centerXAnchor.constraint(equalTo: root.centerXAnchor)
    ])
    view = root
    keepCurrent(self) { $0.refresh() }
  }

  /// Showing the list shows every failure by its server, as opening the popover does.
  func seeFailures() { servers.seeFailures() }

  private func refresh() {
    let broken = servers.offer.problem != nil
    let rows = broken ? [] : ServerListRow.rows(servers)

    problem.isHidden = !broken
    empty.isHidden = broken || !rows.isEmpty

    guard rows != shown else { return }

    shown = rows

    let selected = selectedItem?.row.name
    var fresh: [String: ServerItem] = [:]

    for row in rows {
      let item = items[row.name] ?? ServerItem(row)
      item.row = row
      fresh[row.name] = item
    }

    items = fresh

    let all = rows.compactMap { fresh[$0.name] }
    let tasks = all.filter(\.row.isTask)

    if tasks.isEmpty {
      top = all
      nested = [:]
    } else {
      let others = all.filter { !$0.row.isTask }
      top = (others.isEmpty ? [] : [serversHeader]) + [tasksHeader]
      nested = [ObjectIdentifier(serversHeader): others, ObjectIdentifier(tasksHeader): tasks]
    }

    outline.reloadData()
    outline.expandItem(nil, expandChildren: true)

    if let item = selected.flatMap({ fresh[$0] }), outline.row(forItem: item) >= 0 {
      outline.selectRowIndexes([outline.row(forItem: item)], byExtendingSelection: false)
    }
  }

  private var selectedItem: ServerItem? { outline.selectedRow < 0 ? nil : outline.item(atRow: outline.selectedRow) as? ServerItem }

  /// The clicked row while a context menu is open, else the selected one.
  private var targetItem: ServerItem? { outline.clickedRow >= 0 ? outline.item(atRow: outline.clickedRow) as? ServerItem : selectedItem }

  // MARK: Actions

  @objc private func activateClicked() {
    if outline.clickedRow >= 0, let item = outline.item(atRow: outline.clickedRow) as? ServerItem { activate(item.row) }
  }

  /// Opens a running server's page, shows a running task's log, and starts anything that is not running.
  private func activate(_ row: ServerListRow) {
    guard row.isRunning else { return servers.toggle(row.name) }

    if row.isTask { return showLog(row) }

    if let server = servers.server(named: row.name) { servers.openPage(server) }
  }

  private func showLog(_ row: ServerListRow) { servers.panel?.showLog(row.name) }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    guard let row = targetItem?.row else { return }

    let add = { (title: LocalizedStringResource, action: Selector) in menu.addItem(withTitle: String(localized: title), action: action, keyEquivalent: "").target = self }

    add(row.isRunning ? .serverStop : .serverStart, #selector(toggle))

    if row.isRunning { add(.serverRestart, #selector(restart)) }

    if !row.isTask {
      menu.addItem(.separator())

      if row.state == .running { add(.serverOpenPageCommand, #selector(openPage)) }

      add(.serverCopyAddress, #selector(copyAddress))
    }

    if row.hasLog {
      menu.addItem(.separator())
      add(.serverShowLog, #selector(showClickedLog))
    }
  }

  @objc private func toggle() {
    if let row = targetItem?.row { servers.toggle(row.name) }
  }

  @objc private func restart() {
    guard let row = targetItem?.row, let server = servers.server(named: row.name) else { return }

    Task { await servers.restart(server) }
  }

  @objc private func openPage() {
    if let row = targetItem?.row, let server = servers.server(named: row.name) { servers.openPage(server) }
  }

  @objc private func copyAddress() {
    guard let row = targetItem?.row else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(row.address, forType: .string)
  }

  @objc private func showClickedLog() {
    if let row = targetItem?.row { showLog(row) }
  }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return top.count }

    return nested[ObjectIdentifier(item as AnyObject)]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let item else { return top[index] }

    return (nested[ObjectIdentifier(item as AnyObject)] ?? [])[index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { false }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { outlineView.item(atRow: $0) is ServerItem })
  }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? ServerItem)?.row.name }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    guard let row = (item as? ServerItem)?.row else { return nil }

    let cell = outlineView.makeView(withIdentifier: ServerSidebarCell.identifier, owner: nil) as? ServerSidebarCell ?? ServerSidebarCell()
    cell.show(row)
    return cell
  }
}

/// An outline that hands Return to its owner.
final class ReturnOutlineView: NSOutlineView {
  var onReturn: () -> Void = {}

  override func keyDown(with event: NSEvent) {
    guard event.keyCode == 36 || event.keyCode == 76 else { return super.keyDown(with: event) }

    onReturn()
  }
}

/// A row: the status mark and the name, with how it ended or its address as the tooltip.
private final class ServerSidebarCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("ServerSidebarCell")

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier

    let mark = NSImageView()
    let name = NSTextField(labelWithString: "")

    name.lineBreakMode = .byTruncatingTail

    for view in [mark, name] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    imageView = mark
    textField = name
    NSLayoutConstraint.activate([
      mark.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      mark.centerYAnchor.constraint(equalTo: centerYAnchor),
      name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
      name.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      name.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ServerSidebarCell is built in code") }

  func show(_ row: ServerListRow) {
    let mark = row.mark

    imageView?.image = NSImage(systemSymbolName: mark.symbol, accessibilityDescription: mark.label)?.withSymbolConfiguration(.init(scale: .small))
    imageView?.contentTintColor = mark.color
    textField?.stringValue = row.name
    toolTip = row.ending ?? (row.address.isEmpty ? nil : row.address)
  }
}
