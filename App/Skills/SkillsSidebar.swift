import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A skill's sidebar row. One object per name, so the outline sees the same item across reloads.
final class SkillRow {
  var skill: Skill

  init(_ skill: Skill) { self.skill = skill }
}

/// A project window's skills list: every skill a conversation in the project can use, as the CLI last reported them, grouped by where they come
/// from and narrowed by the filter text. A click shows the skill's file.
final class SkillsSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuItemValidation, NSMenuDelegate {
  enum Grouping: Int, CaseIterable { case none, source }

  var onSelect: (URL) -> Void = { _ in }
  /// Text from the filter field; only skills whose name or description contains it list.
  var query = "" {
    didSet { if query != oldValue { relist() } }
  }
  let outline = NSOutlineView()
  private let project: URL
  private var snapshot: SkillSnapshot?
  private var all: [Skill] = []
  private let empty = NSTextField(labelWithString: String(localized: .skillsEmpty))
  private var grouping = Grouping(rawValue: UserDefaults.standard.object(forKey: "SkillsSidebarGrouping") as? Int ?? Grouping.source.rawValue) ?? .source {
    didSet {
      UserDefaults.standard.set(grouping.rawValue, forKey: "SkillsSidebarGrouping")
      relist()
    }
  }
  private var rows: [AnyObject] = []
  private var nested: [ObjectIdentifier: [AnyObject]] = [:]
  private var skillRows: [String: SkillRow] = [:]
  private var headers: [Skill.Group: SidebarHeader] = [:]
  /// Headers the user closed, by title.
  private var collapsed: Set<String> = []
  private var isReloading = false
  /// The catalog read in progress, cancelled by a newer one so an older catalog never lands last.
  private var reading: Task<Void, Never>?

  init(project: URL) {
    self.project = project
    snapshot = SkillSnapshot.load(for: project)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SkillsSidebar is built in code") }

  override func loadView() {
    outline.configureSidebar(column: "skill", for: self, label: String(localized: .sidebarSkills))
    outline.backgroundColor = .clear
    outline.rowSizeStyle = .default
    outline.target = self
    outline.action = #selector(clickRow(_:))
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center

    let scroll = outline.sidebarScrollView()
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

  /// Takes the lists from the first running session that has reported both, and saves them when they changed. Called inside `keepCurrent`, so it
  /// runs again when a session starts or the CLI reports new commands or context usage.
  func follow(_ sessions: [LiveSession]) {
    let reported = sessions.lazy.compactMap { live -> SkillSnapshot? in
      guard live.isRunning, !live.commands.isEmpty, let skills = live.contextUsage?.skills else { return nil }

      return SkillSnapshot(loadable: skills.skillFrontmatter, commands: live.commands.map(SkillSnapshot.Command.init))
    }.first
    guard let reported, reported != snapshot else { return }

    snapshot = reported
    reported.save(for: project)
    reload()
  }

  /// Reads the catalog again, frontmatter included, since the CLI may not report an edit inside a skill's file.
  func reload() {
    reading?.cancel()
    guard let snapshot else { return show([]) }

    reading = Task { [project] in
      let skills = await Task.detached { SkillCatalog.skills(from: snapshot, project: project) }.value
      guard !Task.isCancelled else { return }

      self.show(skills)
    }
  }

  private func show(_ skills: [Skill]) {
    empty.isHidden = !skills.isEmpty

    guard skills != all else { return }

    all = skills
    relist()
  }

  /// Group By, for the filter bar.
  var sortMenu: NSMenu {
    let item = { (title: String, tag: Int) in
      let item = NSMenuItem(title: title, action: #selector(self.groupBy(_:)), keyEquivalent: "")
      item.tag = tag
      item.target = self
      return item
    }
    let menu = NSMenu(title: String(localized: .sidebarSortAndGroup))
    menu.items = [.sectionHeader(title: String(localized: .menuViewGroupBy)), item(SidebarStyle.Grouping.none.title, Grouping.none.rawValue), item(String(localized: .skillsGroupingSource), Grouping.source.rawValue)]
    return menu
  }

  @objc private func groupBy(_ sender: NSMenuItem) { grouping = Grouping(rawValue: sender.tag) ?? grouping }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(groupBy(_:)) { menuItem.state = menuItem.tag == grouping.rawValue ? .on : .off }

    return true
  }

  private func title(of group: Skill.Group) -> String {
    switch group {
    case .project: String(localized: .skillsGroupProject)
    case .personal: String(localized: .skillsGroupPersonal)
    case .plugins: String(localized: .skillsGroupPlugins)
    case .synced: String(localized: .skillsGroupSynced)
    case .builtIn: String(localized: .skillsGroupBuiltIn)
    case .source(let raw): raw
    case .other: String(localized: .skillsGroupOther)
    }
  }

  /// Rebuilds the rows for the filter text and grouping, keeping the selection.
  private func relist() {
    guard isViewLoaded else { return }

    var listed = query.isEmpty ? all : all.filter { $0.name.localizedStandardContains(query) || $0.description.localizedStandardContains(query) }

    if grouping == .none { listed.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }

    let fresh = listed.map { skill in
      let row = skillRows[skill.name] ?? SkillRow(skill)
      row.skill = skill
      return row
    }
    skillRows = Dictionary(fresh.map { ($0.skill.name, $0) }, uniquingKeysWith: { first, _ in first })
    let selected = outline.selectedRow < 0 ? nil : outline.item(atRow: outline.selectedRow) as? SkillRow
    nested = [:]
    rows = []

    if grouping == .source {
      for group in Array(Set(fresh.map(\.skill.group))).sorted() {
        let header = headers[group] ?? SidebarHeader(title(of: group))
        headers[group] = header
        nested[ObjectIdentifier(header)] = fresh.filter { $0.skill.group == group }
        rows.append(header)
      }
    } else {
      rows = fresh
    }

    isReloading = true
    outline.reloadData()

    for case let header as SidebarHeader in rows where !collapsed.contains(header.title) { outline.expandItem(header) }

    isReloading = false

    guard let selected, outline.row(forItem: selected) >= 0 else { return }

    outline.selectRowIndexes([outline.row(forItem: selected)], byExtendingSelection: false)
  }

  @objc private func clickRow(_ sender: Any?) {
    guard outline.clickedRow >= 0, let file = (outline.item(atRow: outline.clickedRow) as? SkillRow)?.skill.file else { return }

    onSelect(file)
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    guard outline.clickedRow >= 0, let row = outline.item(atRow: outline.clickedRow) as? SkillRow else { return }

    let reveal = menu.addItem(withTitle: String(localized: .changesReveal), action: row.skill.file == nil ? nil : #selector(revealInFinder(_:)), keyEquivalent: "")
    reveal.target = self
    reveal.representedObject = row.skill.file
  }

  @objc private func revealInFinder(_ sender: NSMenuItem) {
    guard let file = sender.representedObject as? URL else { return }

    NSWorkspace.shared.activateFileViewerSelecting([file])
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return rows.count }

    return nested[ObjectIdentifier(item as AnyObject)]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let item else { return rows[index] }

    return (nested[ObjectIdentifier(item as AnyObject)] ?? [])[index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { outlineView.item(atRow: $0) is SkillRow })
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { item is SkillRow ? 40 : 26 }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    guard let row = item as? SkillRow else { return nil }

    let cell = outlineView.makeView(withIdentifier: SkillCell.identifier, owner: nil) as? SkillCell ?? SkillCell()
    cell.show(row.skill)
    return cell
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading, let header = notification.userInfo?["NSObject"] as? SidebarHeader else { return }

    collapsed.remove(header.title)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading, let header = notification.userInfo?["NSObject"] as? SidebarHeader else { return }

    collapsed.insert(header.title)
  }
}
