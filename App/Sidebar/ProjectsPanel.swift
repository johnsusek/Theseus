import AppKit
import Quartz
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A project window's projects column, as Mail lists mailboxes: the projects popover's rows with the window's project selected, over a
/// filter bar with a + button for a new project, a name filter, a last-active filter and a sort and group-by menu. Selecting another row
/// switches the window to it; a switch that does not happen puts the selection back. Group headers collapse like the session list's.
final class ProjectsPanel: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
  /// A run of rows under a header, or untitled when the list is not grouped.
  private struct Group: Equatable {
    let title: String?
    let entries: [ProjectEntry]
  }

  private final class Header {
    let title: String
    let children: [Row]
    init(_ title: String, _ children: [Row]) { self.title = title; self.children = children }
  }

  final class Row {
    let entry: ProjectEntry
    init(_ entry: ProjectEntry) { self.entry = entry }
  }

  unowned let app: AppDelegate
  var current: URL { didSet { selectCurrent() } }
  var onPick: (URL) -> Void = { _ in }
  let outline = NSOutlineView()
  let actions = FileActions()
  let panelControl = QuickLook()
  /// The project whose name is being edited in place.
  var renaming: URL?
  private lazy var bar = SidebarFilterBar(newTitle: String(localized: .projectNew), action: #selector(AppDelegate.openProject(_:)), target: app)
  private lazy var listToBar = outline.enclosingScrollView?.bottomAnchor.constraint(equalTo: bar.topAnchor)
  private lazy var listToEdge = outline.enclosingScrollView?.bottomAnchor.constraint(equalTo: view.bottomAnchor)
  private var groups: [Group] = []
  /// The top-level items: headers, or project rows when the list is not grouped.
  private var items: [AnyObject] = []
  /// Group titles the user closed.
  private var collapsed: Set<String> = []
  private var isReloading = false
  private var query = ""
  var folders = ProjectFolderLookup()

  init(app: AppDelegate, current: URL) {
    self.app = app
    self.current = current
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsPanel is built in code") }

  override func loadView() {
    outline.configureSidebar(column: "project", for: self, label: String(localized: .projectsTitle))
    outline.rowSizeStyle = .default
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    connectActions()
    let scroll = outline.sidebarScrollView()
    view = NSView()

    for child in [scroll, bar] {
      child.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(child)
    }

    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      bar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])

    bar.onQuery = { [unowned self] query in
      self.query = query
      refresh()
    }
    bar.show(query: "", sortMenu: sortMenu()) { [unowned self] in (.menu(ageMenu()), SidebarSettings.shared.projectsStyle.age != nil) }
    keepCurrent(self) { $0.followFilterBar() }
    keepCurrent(self) { $0.refresh() }
  }

  /// Hiding the bar, as the list column's does, gives its room to the list and clears the filter text.
  private func followFilterBar() {
    let shows = SidebarSettings.shared.showsFilterBar
    bar.isHidden = !shows
    (shows ? listToEdge : listToBar)?.isActive = false
    (shows ? listToBar : listToEdge)?.isActive = true

    guard !shows, !query.isEmpty else { return }

    bar.field.stringValue = ""
    query = ""
  }

  func refresh() {
    let style = SidebarSettings.shared.projectsStyle
    let since = style.age.map { Date.now.addingTimeInterval(Double(-$0) * 3600) }
    let pins = Set(SidebarSettings.shared.pinnedProjects)
    let entries = ordered(projectEntries(app.workspace.projects, open: [current], query: query) { pins.contains($0.path) || folders.exists($0) }, by: style.order)
    let pinned = entries.filter { pins.contains($0.path.path) }
    // Pinned projects skip the last-active filter, as open ones do.
    let rest = entries.filter { entry in !pins.contains(entry.path.path) && (entry.isOpen || since.map { entry.lastActive >= $0 } ?? true) }
    var groups = grouped(rest, by: style.grouping)

    if !pinned.isEmpty {
      if style.grouping == .none { groups = rest.isEmpty ? [] : [Group(title: String(localized: .projectsTitle), entries: rest)] }

      groups.insert(Group(title: String(localized: .Components.sidebarSectionPinned), entries: pinned), at: 0)
    }

    guard groups != self.groups else { return }

    self.groups = groups
    items = groups.flatMap { group -> [AnyObject] in
      let rows = group.entries.map(Row.init)
      guard let title = group.title else { return rows }

      return [Header(title, rows)]
    }
    isReloading = true
    outline.reloadData()

    for case let header as Header in items where !collapsed.contains(header.title) { outline.expandItem(header) }

    isReloading = false
    selectCurrent()
  }

  /// `entries` come in attention order.
  private func ordered(_ entries: [ProjectEntry], by order: ProjectListStyle.Order) -> [ProjectEntry] {
    switch order {
    case .attention: entries
    case .lastActive: entries.sorted { ($1.lastActive, $0.name) < ($0.lastActive, $1.name) }
    case .name: entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
  }

  /// Date groups follow the session list's days; status groups follow each project's first mark, with unmarked projects last.
  private func grouped(_ entries: [ProjectEntry], by grouping: SidebarStyle.Grouping) -> [Group] {
    switch grouping {
    case .none:
      return [Group(title: nil, entries: entries)]
    case .date:
      let calendar = Calendar.current
      let today = calendar.startOfDay(for: .now)
      let starts = [today, calendar.date(byAdding: .day, value: -1, to: today) ?? today, calendar.date(byAdding: .day, value: -7, to: today) ?? today, .distantPast]
      let titles = [String(localized: .Components.dateToday), String(localized: .Components.dateYesterday), String(localized: .Components.sidebarSectionPreviousWeek), String(localized: .Components.sidebarSectionOlder)]
      let byStart = Dictionary(grouping: entries) { entry in starts.firstIndex { entry.lastActive >= $0 } ?? starts.count - 1 }
      return titles.indices.compactMap { index in byStart[index].map { Group(title: titles[index], entries: $0) } }
    case .status:
      let byMark = Dictionary(grouping: entries) { $0.marks.first?.rawValue ?? StatusMark.allCases.count }
      let titles = StatusMark.allCases.map(\.title) + [String(localized: .Components.sidebarStatusIdle)]
      return titles.indices.compactMap { index in byMark[index].map { Group(title: titles[index], entries: $0) } }
    }
  }

  /// Selects the window's project when its group is open.
  func selectCurrent() {
    let row = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? Row)?.entry.path.path == current.path }
    guard let row else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([row], byExtendingSelection: false)
    outline.scrollRowToVisible(row)
  }

  private func ageMenu() -> NSMenu {
    let menu = NSMenu(title: String(localized: .menuViewLastMessage))
    let item = { (title: String, tag: Int) in
      let item = NSMenuItem(title: title, action: #selector(self.changeAge(_:)), keyEquivalent: "")
      item.target = self
      item.tag = tag
      return item
    }
    menu.items = [item(String(localized: .sidebarMessageAgeAnyTime), 0), .separator()] + ProjectListStyle.ages.map { item(SidebarStyle.messageAgeTitle($0), $0) }
    return menu
  }

  private func sortMenu() -> NSMenu {
    let menu = NSMenu(title: String(localized: .menuViewSortBy))
    let item = { (title: String, action: Selector, tag: Int) in
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = self
      item.tag = tag
      return item
    }
    let orders = ProjectListStyle.Order.allCases.map { item($0.title, #selector(changeOrder(_:)), $0.rawValue) }
    let groupings = SidebarStyle.Grouping.allCases.map { item($0.title, #selector(changeGrouping(_:)), $0.rawValue) }
    menu.items = [.sectionHeader(title: menu.title)] + orders + [.separator(), .sectionHeader(title: String(localized: .menuViewGroupBy))] + groupings
    return menu
  }

  @objc private func changeAge(_ sender: NSMenuItem) { SidebarSettings.shared.projectsStyle.age = sender.tag == 0 ? nil : sender.tag }

  @objc private func changeOrder(_ sender: NSMenuItem) { SidebarSettings.shared.projectsStyle.order = ProjectListStyle.Order(rawValue: sender.tag) ?? .attention }

  @objc private func changeGrouping(_ sender: NSMenuItem) { SidebarSettings.shared.projectsStyle.grouping = SidebarStyle.Grouping(rawValue: sender.tag) ?? .none }

  func validateSortItem(_ menuItem: NSMenuItem) -> Bool {
    let style = SidebarSettings.shared.projectsStyle

    switch menuItem.action {
    case #selector(changeAge(_:)): menuItem.state = menuItem.tag == (style.age ?? 0) ? .on : .off
    case #selector(changeOrder(_:)): menuItem.state = menuItem.tag == style.order.rawValue ? .on : .off
    case #selector(changeGrouping(_:)): menuItem.state = menuItem.tag == style.grouping.rawValue ? .on : .off
    default: break
    }

    return true
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard let row = outline.item(atRow: outline.selectedRow) as? Row else { return }

    if row.entry.path.path != current.path { onPick(row.entry.path) }
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return items.count }

    return (item as? Header)?.children.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let header = item as? Header else { return items[index] }

    return header.children[index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is Header }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is Header }

  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is Row }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? Header {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    guard let row = item as? Row else { return nil }

    let cell = outlineView.makeView(withIdentifier: ProjectCell.identifier, owner: nil) as? ProjectCell ?? ProjectCell(checks: false)
    cell.show(row.entry, isCurrent: false)
    cell.textField?.delegate = self
    return cell
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading, let header = notification.userInfo?["NSObject"] as? Header else { return }

    collapsed.remove(header.title)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading, let header = notification.userInfo?["NSObject"] as? Header else { return }

    collapsed.insert(header.title)
  }
}
