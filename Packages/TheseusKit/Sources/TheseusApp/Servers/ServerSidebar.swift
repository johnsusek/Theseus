import AppKit
import TheseusCore

/// The sidebar's Run list: the pinned servers and tasks, then the launch.json servers and the tasks.json tasks, under their own headers,
/// a line saying there are none, or a button that says why a file can't be read. A double-click or Return opens a running server's page
/// and starts anything else; the context menu has the rest.
final class ServerSidebar: SidebarListController<WindowServers.Entry>, SidebarList, LinkSource {
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("ServerSidebarCell")
  private static let runningDot = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: String(localized: .statusRunning))?.withSymbolConfiguration(.init(pointSize: 8, weight: .regular))
  /// Keeps the dot's column in a row without one, so names line up.
  private static let noDot = NSImage(size: NSSize(width: 8, height: 8))
  unowned let servers: WindowServers
  private let problem = NSButton(title: String(localized: .serverProblemMenu), target: nil, action: nil)
  private var shown: [WindowServers.Entry] = []

  init(servers: WindowServers, bookmarks: BookmarkStore) {
    self.servers = servers
    super.init(label: String(localized: .sidebarRun), empty: String(localized: .sidebarRunNone), opensOn: [.doubleClick, .returnKey], rowSize: .custom, bookmarks: bookmarks, id: \.id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ServerSidebar is built in code") }

  override var linkProject: URL? { servers.project }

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


  func activate(_ activation: SidebarActivation) {
    keepCurrent(activation) { [weak self] _ in self?.refresh() }
    followLinks(activation)
    servers.seeFailures()
  }

  private func refresh() {
    let broken = servers.offer.problem != nil
    let rows = broken ? [] : servers.entries

    problem.isHidden = !broken
    showsEmpty = !broken && rows.isEmpty

    guard rows != shown else { return }

    shown = rows
    relist()
  }

  override func sections() -> [Section] { [Section(String(localized: .sidebarServers), rows: shown.filter { !$0.id.isTask }), Section(String(localized: .serverTasks), rows: shown.filter(\.id.isTask))] }

  // MARK: Actions

  override func open(_ row: WindowServers.Entry) { servers.activate(row.id) }

  /// A right-click on no row shows the selected row's menu.
  override func menuNeedsUpdate(_ menu: NSMenu) {
    super.menuNeedsUpdate(menu)

    guard outline.clickedRow < 0, let row = selectedRows.first else { return }

    menu.items = menuItems(for: row)
  }

  override func menuItems(for row: WindowServers.Entry) -> [NSMenuItem] {
    let items = servers.items(for: row.id)
    let links = linkItems(for: row)
    return items.isEmpty || links.isEmpty ? items + links : items + [.separator()] + links
  }

  // MARK: Outline

  override func typeSelectTitle(of row: WindowServers.Entry) -> String? { row.name }

  override func lines(of row: WindowServers.Entry) -> Int { 2 }

  /// A green dot while the entry runs, the name, under it the entry's detail, red after a failure, and at the end the button that
  /// starts or stops it, with the command as the tooltip.
  override func cell(for row: WindowServers.Entry, shown: NSView?) -> NSView? {
    let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.cellIdentifier, followsRowSize: true) { RunButton() }
    cell.iconWidth = 10
    cell.show(icon: row.state == .running ? Self.runningDot : Self.noDot, tint: .systemGreen)
    cell.show(title: row.name, subtitle: row.detail)
    cell.subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    cell.subtitleColor = row.state == .failed ? .systemRed : .secondaryLabelColor
    cell.subtitle.lineBreakMode = .byTruncatingMiddle
    cell.toolTip = row.command.isEmpty ? nil : row.command
    cell.setAccessibilityValue(row.mark.label)

    if let button = cell.trailing as? RunButton {
      button.show(row, in: cell)
      button.onClick = { [weak self] in self?.servers.toggle(row.id) }
    }

    return cell
  }
}
