import AppKit
import ClaudeWorkspace
import TheseusUI

/// The sidebar's Conversations row, which stands for every project's conversations.
private final class AllConversationsRow {}

/// A sidebar row under Conversations.
private final class SectionRow {
  let section: ProjectsSection

  init(_ section: ProjectsSection) { self.section = section }
}

/// A sidebar row: a symbol, a title and how many conversations it holds.
private final class ProjectsSidebarCell: NSTableCellView {
  private let count = NSTextField(labelWithString: "")

  init(_ identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier

    let image = NSImageView()
    let label = cellLabel()
    image.translatesAutoresizingMaskIntoConstraints = false
    image.setContentHuggingPriority(.required, for: .horizontal)
    count.textColor = .secondaryLabelColor
    count.translatesAutoresizingMaskIntoConstraints = false
    count.setContentCompressionResistancePriority(.required, for: .horizontal)
    imageView = image
    textField = label
    addSubview(image)
    addSubview(label)
    addSubview(count)
    NSLayoutConstraint.activate([
      image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      image.centerYAnchor.constraint(equalTo: centerYAnchor),
      label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
      count.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
      count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      count.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsSidebarCell is built in code") }

  func show(_ title: String, symbol: String, count: Int?, tip: String? = nil) {
    textField?.stringValue = title
    imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    self.count.stringValue = count?.formatted() ?? ""
    // Zero shows no count, as in Mail.
    self.count.isHidden = (count ?? 0) == 0
    toolTip = tip
  }
}

/// The Projects window's sidebar: Conversations, which opens onto the projects, then a row per `ProjectsSection`. Picking a project
/// narrows the table to it.
final class ProjectsSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
  private static let showsProjectsKey = "ProjectsShowsProjects"
  private static let scopeKey = "ProjectsScope"
  private static let sectionKey = "ProjectsSection"
  private static let cell = NSUserInterfaceItemIdentifier("ProjectsSidebarCell")
  private let outline = NSOutlineView()
  private let all = AllConversationsRow()
  private let sections = ProjectsSection.allCases.map(SectionRow.init)
  private var projects: [ProjectRow] = []
  /// Whether Conversations is open, which it is not at first.
  private var showsProjects = UserDefaults.standard.bool(forKey: showsProjectsKey)
  /// The path of the project picked, nil for Conversations or a section.
  private(set) var scopePath = UserDefaults.standard.string(forKey: scopeKey)
  /// The row under Conversations picked, nil for Conversations or a project.
  private(set) var section = UserDefaults.standard.string(forKey: sectionKey).flatMap(ProjectsSection.init)
  private var isReloading = false
  /// The pick changed.
  var onPick: () -> Void = {}
  /// A project row's context menu.
  var menuItems: (URL) -> [NSMenuItem] = { _ in [] }
  /// The count beside a section's row, nil for none.
  var badge: (ProjectsSection) -> Int? = { _ in nil }

  /// The project picked, nil for every project's conversations.
  var scope: ProjectRow? { projects.first { $0.path.path == scopePath } }

  override func loadView() {
    outline.configureSidebar(column: "project", for: self, label: String(localized: .projectsTitle))
    outline.rowSizeStyle = .default
    outline.allowsEmptySelection = false
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    view = outline.sidebarScrollView()
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard let project = outline.item(atRow: outline.clickedRow) as? ProjectRow else { return menu.removeAllItems() }

    menu.items = menuItems(project.path)
  }

  /// Lists `projects` under Conversations and selects the pick, which goes back to Conversations when its project is gone or hidden.
  func show(_ projects: [ProjectRow]) {
    let old = self.projects
    let top: [AnyObject] = [all] + sections
    isReloading = true
    outline.animateChildren(of: nil, oldChildren: { $0 == nil ? top : $0 === self.all ? old : [] }, newChildren: { $0 == nil ? top : $0 === self.all ? projects : [] }) { self.projects = projects }

    if showsProjects, !projects.isEmpty { outline.expandItem(all) }

    // A project under a closed Conversations has no row to select.
    if let scope, outline.row(forItem: scope) < 0 { scopePath = nil }

    var picked: AnyObject = scope ?? all

    if let row = sections.first(where: { $0.section == section }) { picked = row }

    outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: picked)), byExtendingSelection: false)
    isReloading = false
    refreshCells()
  }

  /// Picks `section`'s row, as a click on it would.
  func pick(_ section: ProjectsSection) {
    guard let row = sections.first(where: { $0.section == section }) else { return }

    outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: row)), byExtendingSelection: false)
  }

  /// Shows each visible row's current count.
  func refreshCells() {
    for row in 0..<outline.numberOfRows {
      guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? ProjectsSidebarCell, let item = outline.item(atRow: row) else { continue }

      configure(cell, item)
    }
  }

  private func configure(_ cell: ProjectsSidebarCell, _ item: Any) {
    if let row = item as? SectionRow { return cell.show(row.section.title, symbol: row.section.symbol, count: badge(row.section)) }

    guard let project = item as? ProjectRow else { return cell.show(String(localized: .projectsConversations), symbol: "tray.full", count: projects.reduce(0) { $0 + $1.conversations.sessions.count }) }

    cell.show(project.conversations.project.name, symbol: "folder", count: project.conversations.sessions.count, tip: (project.path.path as NSString).abbreviatingWithTildeInPath)
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return 1 + sections.count }

    return item is AllConversationsRow ? projects.count : 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard item == nil else { return projects[index] }

    return index == 0 ? all : sections[index - 1]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is AllConversationsRow && !projects.isEmpty }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    let cell = outlineView.makeView(withIdentifier: Self.cell, owner: self) as? ProjectsSidebarCell ?? ProjectsSidebarCell(Self.cell)
    configure(cell, item)
    return cell
  }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? ProjectRow)?.conversations.project.name }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading else { return }

    let item = outline.item(atRow: outline.selectedRow)
    scopePath = (item as? ProjectRow)?.path.path
    section = (item as? SectionRow)?.section
    UserDefaults.standard.set(scopePath, forKey: Self.scopeKey)
    UserDefaults.standard.set(section?.rawValue, forKey: Self.sectionKey)
    onPick()
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    remember(shows: true)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    remember(shows: false)
  }

  private func remember(shows: Bool) {
    guard !isReloading else { return }

    showsProjects = shows
    UserDefaults.standard.set(shows, forKey: Self.showsProjectsKey)
  }
}
