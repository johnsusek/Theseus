import AppKit
import TheseusCore
import TheseusUI

/// A server's or task's sidebar row. One object per job, so the outline sees the same item across reloads.
private final class ServerItem {
  var row: ServerListRow

  init(_ row: ServerListRow) { self.row = row }
}

/// The sidebar's Run list: the pinned servers and tasks, then the launch.json servers and the tasks.json tasks, under their own headers,
/// a line saying there are none, or a button that says why a file can't be read. A double-click or Return opens a running server's page
/// and starts anything else; the context menu has the rest.
final class ServerSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, LinkSource {
  let outline = ReturnOutlineView()
  unowned let servers: WindowServers
  private let pins: LinkStore
  private let empty = NSTextField(labelWithString: String(localized: .sidebarRunNone))
  private let problem = NSButton(title: String(localized: .serverProblemMenu), target: nil, action: nil)
  private let serversHeader = SidebarHeader(String(localized: .sidebarServers))
  private let tasksHeader = SidebarHeader(String(localized: .serverTasks))
  private let pinnedHeader = SidebarHeader(String(localized: SidebarSection.pinnedTitle))
  /// The headers with rows under them.
  private var top: [SidebarHeader] = []
  private var nested: [ObjectIdentifier: [ServerItem]] = [:]
  private var items: [PreviewServers.JobID: ServerItem] = [:]
  private var shown: [ServerListRow] = []
  private var pinnedIds: [String] = []

  init(servers: WindowServers, pins: LinkStore) {
    self.servers = servers
    self.pins = pins
    super.init(nibName: nil, bundle: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: LinkStore.pinsChanged, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(bookmarksChanged), name: LinkStore.bookmarksChanged, object: nil)
  }

  @objc private func pinsChanged() {
    if isViewLoaded, !view.isHidden { refresh() }
  }

  private func link(_ row: ServerListRow) -> ItemLink? {
    servers.project.map { ItemLink(row.isTask ? .task : .server, project: $0, key: row.name, title: row.name) }
  }

  var selectedLinks: [ItemLink] { outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? ServerItem).flatMap { link($0.row) } } }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ServerSidebar is built in code") }

  override func loadView() {
    let root = NSView()
    let menu = NSMenu()
    let scroll = outline.sidebarScrollView()

    outline.configureSidebar(column: "server", for: self, label: String(localized: .sidebarRun))
    outline.backgroundColor = .clear
    outline.target = self
    outline.doubleAction = #selector(activateClicked)
    outline.onReturn = { [unowned self] in
      if let item = selectedItem { servers.activate(item.row.job) }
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
  }

  func activate(_ activation: SidebarActivation) {
    keepCurrent(activation) { [weak self] _ in self?.refresh() }
    servers.seeFailures()
  }

  private func refresh() {
    let broken = servers.offer.problem != nil
    let rows = broken ? [] : servers.entries.map(ServerListRow.init)
    let pinned = servers.project.map { pins.pins(in: $0).filter { $0.kind == .server || $0.kind == .task }.map { ($0.kind == .task ? "task/" : "server/") + $0.key } } ?? []

    problem.isHidden = !broken
    empty.isHidden = broken || !rows.isEmpty

    guard rows != shown || pinned != pinnedIds else { return }

    shown = rows
    pinnedIds = pinned

    let selected = selectedItem?.row.job
    var fresh: [PreviewServers.JobID: ServerItem] = [:]

    for row in rows {
      let item = items[row.job] ?? ServerItem(row)
      item.row = row
      fresh[row.job] = item
    }

    items = fresh

    let split = pinnedFirst(rows.compactMap { fresh[$0.job] }, pinned: pinned) { $0.row.id }

    nested = [ObjectIdentifier(pinnedHeader): split.pinned, ObjectIdentifier(serversHeader): split.rest.filter { !$0.row.isTask }, ObjectIdentifier(tasksHeader): split.rest.filter(\.row.isTask)]
    top = [pinnedHeader, serversHeader, tasksHeader].filter { nested[ObjectIdentifier($0)]?.isEmpty == false }

    outline.reloadData()
    outline.expandItem(nil, expandChildren: true)

    // A reload keeps the selected row's index, which may now be a header's.
    guard let item = selected.flatMap({ fresh[$0] }), outline.row(forItem: item) >= 0 else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([outline.row(forItem: item)], byExtendingSelection: false)
  }

  private var selectedItem: ServerItem? { outline.selectedRow < 0 ? nil : outline.item(atRow: outline.selectedRow) as? ServerItem }

  /// The clicked row while a context menu is open, else the selected one.
  private var targetItem: ServerItem? { outline.clickedRow >= 0 ? outline.item(atRow: outline.clickedRow) as? ServerItem : selectedItem }

  // MARK: Actions

  @objc private func activateClicked() {
    if outline.clickedRow >= 0, let item = outline.item(atRow: outline.clickedRow) as? ServerItem { servers.activate(item.row.job) }
  }

  private func showLog(_ row: ServerListRow) { servers.panel?.showLog(row.job) }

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

    guard let link = link(row) else { return }

    menu.addItem(.separator())
    for linkItem in linkMenuItems([link]) { menu.addItem(linkItem) }
  }

  @objc private func toggle() {
    if let row = targetItem?.row { servers.toggle(row.job) }
  }

  @objc private func restart() {
    guard let row = targetItem?.row, let server = servers.run(row.job) else { return }

    Task { await servers.restart(server) }
  }

  @objc private func openPage() {
    if let row = targetItem?.row, let server = servers.run(row.job) { servers.openPage(server) }
  }

  @objc private func copyAddress() {
    guard let address = targetItem?.row.address else { return }

    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(address, forType: .string)
  }

  @objc private func showClickedLog() {
    if let row = targetItem?.row { showLog(row) }
  }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return shown.isEmpty ? 0 : top.count }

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
    cell.bookmark.isBookmarked = isBookmarked(row)
    return cell
  }

  private func isBookmarked(_ row: ServerListRow) -> Bool { servers.project.map { pins.isBookmarked(row.isTask ? .task : .server, project: $0, key: row.name) } ?? false }

  @objc private func bookmarksChanged() {
    guard isViewLoaded else { return }

    for index in 0..<outline.numberOfRows {
      guard let row = (outline.item(atRow: index) as? ServerItem)?.row, let cell = outline.view(atColumn: 0, row: index, makeIfNecessary: false) as? ServerSidebarCell else { continue }

      cell.bookmark.isBookmarked = isBookmarked(row)
    }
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
  let bookmark = BookmarkBadge()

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
    bookmark.place(in: self, after: name, before: trailingAnchor, inset: 6)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ServerSidebarCell is built in code") }

  func show(_ row: ServerListRow) {
    let mark = row.mark

    imageView?.image = NSImage(systemSymbolName: mark.symbol, accessibilityDescription: mark.label)?.withSymbolConfiguration(.init(scale: .small))
    imageView?.contentTintColor = mark.color
    textField?.stringValue = row.name
    toolTip = row.ending ?? row.address
  }
}
