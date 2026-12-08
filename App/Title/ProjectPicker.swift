import AppKit
import ClaudeWorkspace

/// The projects popover: every project with its folder icon and unread count, a check on the window's own, sorted,
/// grouped and filtered by its own settings, its rows acting like a menu's items. The filter field keeps the keyboard: arrows move the
/// selection, Return or a click brings the project's window forward or opens one, Esc closes, and Tab moves on to the bar's buttons.
/// The + button opens a folder. One is made per opening, so it stops following
/// the workspace once it closes.
final class ProjectPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  private enum Row {
    case header(String)
    case project(ProjectEntry)
  }

  unowned let app: AppDelegate
  /// The project of the window the popover belongs to.
  let current: URL
  var onDone: () -> Void = {}
  private let table = NSTableView()
  private lazy var bar = SidebarFilterBar(newTitle: String(localized: .projectOpen), action: #selector(openFolder(_:)), target: self)
  private let grip = PopoverHeightGrip(key: "ProjectPickerHeight")
  private var sections: [ProjectSection]?
  private var rows: [Row] = []
  private var pointer: PointerSelection?
  private var query = ""
  /// Whether each folder exists, read once per opening.
  private var folders: [String: Bool] = [:]

  init(app: AppDelegate, current: URL) {
    self.app = app
    self.current = current
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectPicker is built in code") }

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .sourceList
    // Rows take the height of the sidebar size picked in System Settings.
    table.rowSizeStyle = .default
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(clickRow(_:))
    table.setAccessibilityLabel(String(localized: .projectsTitle))
    pointer = PointerSelection(table) { [unowned self] row in
      if entry(at: row) != nil { table.selectRowIndexes([row], byExtendingSelection: false) }
    }

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = NSView()

    for child in [scroll, bar] {
      child.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(child)
    }

    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: view.topAnchor),
      bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
    ])
    grip.attach(to: view)
    bar.loopKeyViews()
    grip.onChange = { [unowned self] in fit() }

    bar.show(query: "", sortMenu: ProjectListCommands.shared.sortMenu) { (.menu(ProjectListCommands.shared.filterMenu), SidebarSettings.shared.projectStyle.isFiltered) }
    bar.onQuery = { [unowned self] query in
      self.query = query
      refresh()
    }
    bar.onCommand = { [unowned self] command in
      switch command {
      case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
      case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
      case #selector(NSResponder.insertNewline(_:)): open(row: table.selectedRow)
      case #selector(NSResponder.cancelOperation(_:)):
        // Esc clears the filter first.
        guard bar.field.stringValue.isEmpty else { return false }

        onDone()
      default: return false
      }

      return true
    }
    keepCurrent(self) { $0.refresh() }
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(bar.field)
  }

  /// Rebuilds the rows when the sections change, keeping the selected project selected, or selecting the window's own the first time.
  private func refresh() {
    let sections = projectSections(app.workspace.projects, open: app.openProjects, recent: NSDocumentController.shared.recentDocumentURLs, scratch: app.workspace.scratchDirectory, style: SidebarSettings.shared.projectStyle, query: query, now: .now) { folder in
      if let known = folders[folder.path] { return known }

      let exists = FileManager.default.fileExists(atPath: folder.path)
      folders[folder.path] = exists
      return exists
    }

    guard sections != self.sections else { return }

    let selected = entry(at: table.selectedRow)?.path ?? (self.sections == nil ? current : nil)
    self.sections = sections
    rows = sections.flatMap { section in (section.title.map { [Row.header($0)] } ?? []) + section.entries.map(Row.project) }
    table.reloadData()

    if let row = rows.firstIndex(where: { if case .project(let entry) = $0 { entry.path.path == selected?.path } else { false } }) {
      table.selectRowIndexes([row], byExtendingSelection: false)
      table.scrollRowToVisible(row)
    }

    fit()
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    fit()
  }

  /// As tall as the rows, up to the grip's limit.
  private func fit() {
    guard let scroll = table.enclosingScrollView else { return }

    let rowsHeight = rows.isEmpty ? 0 : table.rect(ofRow: rows.count - 1).maxY
    let size = NSSize(width: 320, height: grip.height(rows: rowsHeight, in: scroll))
    if size != preferredContentSize { preferredContentSize = size }
  }

  private func entry(at row: Int) -> ProjectEntry? {
    guard rows.indices.contains(row), case .project(let entry) = rows[row] else { return nil }

    return entry
  }

  private func moveSelection(by step: Int) {
    let projects = rows.indices.filter { entry(at: $0) != nil }

    guard let first = projects.first, let last = projects.last else { return }

    let index = projects.firstIndex(of: table.selectedRow).map { $0 + step }
    let row = index.map { projects[min(max($0, 0), projects.count - 1)] } ?? (step > 0 ? first : last)
    table.selectRowIndexes([row], byExtendingSelection: false)
    table.scrollRowToVisible(row)
  }

  /// Lets a drag from the button that opened the popover pick a project on release.
  func trackPress() {
    trackMenuPress(in: table, select: { row in
      if entry(at: row) != nil { table.selectRowIndexes([row], byExtendingSelection: false) }
    }, open: { open(row: table.selectedRow) })
  }

  @objc private func clickRow(_ sender: Any?) { open(row: table.clickedRow) }

  private func open(row: Int) {
    guard let entry = entry(at: row) else { return }

    onDone()

    if entry.path.path != current.path { app.showProject(at: entry.path) }
  }

  @objc private func openFolder(_ sender: Any?) {
    onDone()
    app.openProject(sender)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { entry(at: row) == nil }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { entry(at: row) == nil ? nil : MenuRowView() }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { entry(at: row) != nil }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { entry(at: row) == nil ? 26 : tableView.rowHeight }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let entry = entry(at: row) else {
      guard case .header(let title) = rows[row] else { return nil }

      let cell = tableView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = title
      return cell
    }

    let cell = tableView.makeView(withIdentifier: ProjectCell.identifier, owner: nil) as? ProjectCell ?? ProjectCell()
    cell.show(entry, isCurrent: entry.path.path == current.path)
    return cell
  }
}

/// A project's row: a check on the window's own project, the folder icon, then the name after a status dot in the sidebar's colors.
private final class ProjectCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("ProjectCell")
  private let check = NSImageView()
  private let icon = NSImageView()
  private let name = cellLabel()
  private let dot = NSImageView(image: statusDotImage)

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    textField = name
    imageView = icon
    check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
    check.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    dot.setContentHuggingPriority(.required, for: .horizontal)

    let row = NSStackView(views: [check, icon, dot, name])
    row.spacing = 6
    row.setCustomSpacing(4, after: dot)
    row.setHuggingPriority(.defaultLow, for: .horizontal)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      check.widthAnchor.constraint(equalToConstant: 12),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectCell is built in code") }

  func show(_ entry: ProjectEntry, isCurrent: Bool) {
    check.alphaValue = isCurrent ? 1 : 0
    icon.image = folderIcon(entry.path)
    name.stringValue = entry.name
    dot.isHidden = entry.waiting == 0 && entry.unread == 0
    dot.contentTintColor = entry.waiting > 0 ? .systemOrange : .systemBlue
    toolTip = entry.path.path
    setAccessibilityLabel(([entry.name] + entry.marks.map(\.title)).joined(separator: ", "))
  }
}

/// Finder's icon for `folder`, custom icons included, read once per folder.
@MainActor
func folderIcon(_ folder: URL) -> NSImage {
  if let icon = folderIcons[folder.path] { return icon }

  let icon = NSWorkspace.shared.icon(forFile: folder.path)
  folderIcons[folder.path] = icon
  return icon
}

@MainActor private var folderIcons: [String: NSImage] = [:]

/// The projects popover's sort, grouping and filter menus, and the commands they send.
@MainActor
final class ProjectListCommands: NSObject, NSMenuItemValidation {
  static let shared = ProjectListCommands()

  private var style: ProjectListStyle {
    get { SidebarSettings.shared.projectStyle }
    set { SidebarSettings.shared.projectStyle = newValue }
  }

  /// A fresh menu each time, since the bar adds its symbol item to it.
  var sortMenu: NSMenu {
    let menu = NSMenu(title: String(localized: .sidebarSortAndGroup))
    let orders = ProjectListStyle.Order.allCases.map { item($0.title, #selector(sortProjects(_:)), $0.rawValue) }
    let groupings = ProjectListStyle.Grouping.allCases.map { item($0.title, #selector(groupProjects(_:)), $0.rawValue) }
    menu.items = [.sectionHeader(title: String(localized: .menuViewSortBy))] + orders + [.separator(), .sectionHeader(title: String(localized: .menuViewGroupBy))] + groupings
    return menu
  }

  var filterMenu: NSMenu {
    let menu = NSMenu(title: String(localized: .projectsFilter))
    let ages = SidebarStyle.messageAges.map { item(SidebarStyle.messageAgeTitle($0), #selector(changeActiveAge(_:)), $0) }
    menu.items = [item(String(localized: .projectsFilterInWindow), #selector(toggleInWindowOnly(_:)), 0), .separator(), .sectionHeader(title: String(localized: .projectsFilterLastActive)), item(String(localized: .sidebarMessageAgeAnyTime), #selector(changeActiveAge(_:)), 0)] + ages
    return menu
  }

  private func item(_ title: String, _ action: Selector, _ tag: Int) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.tag = tag
    item.target = self
    return item
  }

  @objc func sortProjects(_ sender: NSMenuItem) {
    guard let order = ProjectListStyle.Order(rawValue: sender.tag) else { return }

    style.order = order
  }

  @objc func groupProjects(_ sender: NSMenuItem) {
    guard let grouping = ProjectListStyle.Grouping(rawValue: sender.tag) else { return }

    style.grouping = grouping
  }

  @objc func toggleInWindowOnly(_ sender: Any?) { style.inWindowOnly.toggle() }

  @objc func changeActiveAge(_ sender: NSMenuItem) { style.activeAge = sender.tag == 0 ? nil : sender.tag }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(sortProjects(_:)): menuItem.state = menuItem.tag == style.order.rawValue ? .on : .off
    case #selector(groupProjects(_:)): menuItem.state = menuItem.tag == style.grouping.rawValue ? .on : .off
    case #selector(toggleInWindowOnly(_:)): menuItem.state = style.inWindowOnly ? .on : .off
    case #selector(changeActiveAge(_:)): menuItem.state = menuItem.tag == (style.activeAge ?? 0) ? .on : .off
    default: break
    }

    return true
  }
}
