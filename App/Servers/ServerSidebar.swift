import AppKit
import TheseusCore
import TheseusUI

/// The sidebar's Run list: the pinned servers and tasks, then the launch.json servers and the tasks.json tasks, under their own headers,
/// a line saying there are none, or a button that says why a file can't be read. A double-click or Return opens a running server's page
/// and starts anything else; the context menu has the rest.
final class ServerSidebar: SidebarListController<ServerListRow>, SidebarList, LinkSource {
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("ServerSidebarCell")
  unowned let servers: WindowServers
  private let pins: LinkStore
  private let problem = NSButton(title: String(localized: .serverProblemMenu), target: nil, action: nil)
  private var shown: [ServerListRow] = []
  private var pinnedIds: [String] = []

  init(servers: WindowServers, pins: LinkStore) {
    self.servers = servers
    self.pins = pins
    super.init(label: String(localized: .sidebarRun), empty: String(localized: .sidebarRunNone), headers: .open, opensOn: [.doubleClick, .returnKey], rowSize: .custom, id: \.id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ServerSidebar is built in code") }

  private func link(_ row: ServerListRow) -> ItemLink? {
    servers.project.map { ItemLink(row.isTask ? .task : .server, project: $0, key: row.name, title: row.name) }
  }

  var selectedLinks: [ItemLink] { selectedRows.compactMap(link) }

  /// The problem button sits over the list, centered, in place of the empty line.
  override func loadView() {
    super.loadView()
    problem.target = servers
    problem.action = #selector(WindowServers.showLaunchFileProblem(_:))
    problem.bezelStyle = .push
    problem.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(problem)
    NSLayoutConstraint.activate([
      problem.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      problem.centerXAnchor.constraint(equalTo: view.centerXAnchor)
    ])
  }

  /// Green while the project has servers or tasks.
  var tint: NSColor? { servers.entries.isEmpty ? nil : .systemGreen }

  func activate(_ activation: SidebarActivation) {
    keepCurrent(activation) { [weak self] _ in
      self?.refresh()
      self?.refreshBookmarks()
    }
    servers.seeFailures()
  }

  private func refresh() {
    let broken = servers.offer.problem != nil
    let rows = broken ? [] : servers.entries.map(ServerListRow.init)
    let pinned = servers.project.map { pins.pins(in: $0).filter { $0.kind == .server || $0.kind == .task }.map { ($0.kind == .task ? "task/" : "server/") + $0.key } } ?? []

    problem.isHidden = !broken
    showsEmpty = !broken && rows.isEmpty

    guard rows != shown || pinned != pinnedIds else { return }

    shown = rows
    pinnedIds = pinned
    relist()
  }

  override func sections() -> [Section] {
    let split = pinnedFirst(shown, pinned: pinnedIds) { $0.id }
    return [Section(String(localized: SidebarSection.pinnedTitle), rows: split.pinned), Section(String(localized: .sidebarServers), rows: split.rest.filter { !$0.isTask }), Section(String(localized: .serverTasks), rows: split.rest.filter(\.isTask))]
  }

  /// The clicked row while a context menu is open, else the selected one.
  private var targetRow: ServerListRow? { outline.clickedRow >= 0 ? row(at: outline.clickedRow) : selectedRows.first }

  // MARK: Actions

  override func open(_ row: ServerListRow) { servers.activate(row.job) }

  private func showLog(_ row: ServerListRow) { servers.panel?.showLog(row.job) }

  /// A right-click on no row shows the selected row's menu.
  override func menuNeedsUpdate(_ menu: NSMenu) {
    super.menuNeedsUpdate(menu)

    guard outline.clickedRow < 0, let row = targetRow else { return }

    menu.items = menuItems(for: row)
  }

  override func menuItems(for row: ServerListRow) -> [NSMenuItem] {
    var items: [NSMenuItem] = []
    let add = { (title: LocalizedStringResource, action: Selector) in
      let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
      item.target = self
      items.append(item)
    }

    add(row.isRunning ? .serverStop : .serverStart, #selector(toggle))

    if row.isRunning { add(.serverRestart, #selector(restart)) }

    if !row.isTask {
      items.append(.separator())

      if row.state == .running { add(.serverOpenPageCommand, #selector(openPage)) }

      add(.serverCopyAddress, #selector(copyAddress))
    }

    if row.hasLog {
      items.append(.separator())
      add(.serverShowLog, #selector(showClickedLog))
    }

    guard let link = link(row) else { return items }

    return items + [.separator()] + linkMenuItems([link])
  }

  @objc private func toggle() {
    if let row = targetRow { servers.toggle(row.job) }
  }

  @objc private func restart() {
    guard let row = targetRow, let server = servers.run(row.job) else { return }

    Task { await servers.restart(server) }
  }

  @objc private func openPage() {
    if let row = targetRow, let server = servers.run(row.job) { servers.openPage(server) }
  }

  @objc private func copyAddress() {
    if let address = targetRow?.address { copyToPasteboard(address) }
  }

  @objc private func showClickedLog() {
    if let row = targetRow { showLog(row) }
  }

  // MARK: Outline

  override func typeSelectTitle(of row: ServerListRow) -> String? { row.name }

  /// The status mark and the name, with how it ended or its address as the tooltip.
  override func cell(for row: ServerListRow, shown: NSView?) -> NSView? {
    let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.cellIdentifier, followsRowSize: true, showsBookmark: true)
    let mark = row.mark
    cell.iconWidth = 16
    cell.show(icon: NSImage(systemSymbolName: mark.symbol, accessibilityDescription: mark.label)?.withSymbolConfiguration(.init(scale: .small)), tint: mark.color)
    cell.show(title: row.name)
    cell.toolTip = row.ending ?? row.address
    cell.bookmark.isBookmarked = servers.project.map { pins.isBookmarked(row.isTask ? .task : .server, project: $0, key: row.name) } ?? false
    return cell
  }

  /// Cells read their bookmark as the outline makes them, so reading the bookmarks here follows them for the cells made already.
  private func refreshBookmarks() {
    _ = pins.bookmarks
    refreshCells()
  }
}
