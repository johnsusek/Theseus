import AppKit
import TheseusUI

/// A Projects window sidebar row: Conversations, which stands for every project's conversations, a project under it, or a section.
@MainActor
enum ProjectsSidebarRow {
  case all
  case project(ProjectConversations)
  case section(ProjectsSection)

  enum ID: Hashable {
    case all
    case project(String)
    case section(ProjectsSection)
  }

  var id: ID {
    switch self {
    case .all: .all
    case .project(let project): .project(project.project.path.path)
    case .section(let section): .section(section)
    }
  }
}

/// The Projects window's sidebar: Conversations, which opens onto the projects, then a row per `ProjectsSection`. Picking a project
/// narrows the table to it.
final class ProjectsSidebar: SidebarListController<ProjectsSidebarRow> {
  private static let showsProjectsKey = "ProjectsShowsProjects"
  private static let scopeKey = "ProjectsScope"
  private static let sectionKey = "ProjectsSection"
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("ProjectsSidebarRow")
  private var projects: [ProjectConversations] = []
  /// Whether Conversations is open, which it is not at first.
  private var showsProjects = UserDefaults.standard.bool(forKey: showsProjectsKey)
  /// The path of the project picked, nil for Conversations or a section.
  private(set) var scopePath = UserDefaults.standard.string(forKey: scopeKey)
  /// The row under Conversations picked, nil for Conversations or a project.
  private(set) var section = UserDefaults.standard.string(forKey: sectionKey).flatMap(ProjectsSection.init)
  /// The pick changed.
  var onPick: () -> Void = {}
  /// A project row's context menu.
  var projectMenu: (URL) -> [NSMenuItem] = { _ in [] }
  /// The count beside a section's row, nil for none.
  var badge: (ProjectsSection) -> Int? = { _ in nil }

  /// The project picked, nil for every project's conversations.
  var scope: ProjectConversations? { projects.first { $0.project.path.path == scopePath } }

  init() {
    super.init(label: String(localized: .projectsTitle), empty: "", opensOn: .selectionChange, id: \.id)
    outline.allowsEmptySelection = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsSidebar is built in code") }

  /// Lists `projects` under Conversations and selects the pick, which goes back to Conversations when its project is gone or hidden.
  func show(_ projects: [ProjectConversations]) {
    self.projects = projects
    relist(animated: true)

    if showsProjects { setOpen(true) { $0.id == .all } }

    let picked = section.map(ProjectsSidebarRow.ID.section) ?? scopePath.map(ProjectsSidebarRow.ID.project) ?? .all
    guard selectedRows.first?.id != picked, !select(picked, waits: false) else { return }

    // A project under a closed Conversations has no row to select.
    scopePath = nil
    select(ProjectsSidebarRow.ID.all, waits: false)
  }

  /// The row picked: Conversations, a project or a section.
  var place: ProjectsSidebarRow.ID { section.map(ProjectsSidebarRow.ID.section) ?? scopePath.map(ProjectsSidebarRow.ID.project) ?? .all }

  /// Picks the row of `place`, as a click on it would, opening Conversations for a project under it. A project no longer listed picks
  /// Conversations.
  func go(to place: ProjectsSidebarRow.ID) {
    var row = ProjectsSidebarRow.all

    if case .section(let picked) = place { row = .section(picked) }

    if case .project(let path) = place, let project = projects.first(where: { $0.project.path.path == path }) {
      setOpen(true) { $0.id == .all }
      row = .project(project)
    }

    select(row.id, waits: false)
    open(row)
  }

  /// Picks `section`'s row, as a click on it would.
  func pick(_ picked: ProjectsSection) {
    guard picked != section else { return }

    select(ProjectsSidebarRow.ID.section(picked), waits: false)
    open(.section(picked))
  }

  override func sections() -> [Section] { [Section(rows: [.all] + ProjectsSection.allCases.map(ProjectsSidebarRow.section))] }

  override func children(of row: ProjectsSidebarRow) -> [ProjectsSidebarRow] {
    guard case .all = row else { return [] }

    return projects.map(ProjectsSidebarRow.project)
  }

  /// A symbol, a title and how many conversations the row holds; zero shows no count, as in Mail.
  override func cell(for row: ProjectsSidebarRow, shown: NSView?) -> NSView? {
    let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.cellIdentifier, followsRowSize: true) {
      let count = NSTextField(labelWithString: "")
      count.textColor = .secondaryLabelColor
      return count
    }
    var title = String(localized: .projectsConversations)
    var symbol = "tray.full"
    var count = projects.reduce(0) { $0 + $1.sessions.count }
    cell.toolTip = nil

    switch row {
    case .all:
      break
    case .project(let project):
      title = project.project.name
      symbol = "folder"
      count = project.sessions.count
      cell.toolTip = (project.project.path.path as NSString).abbreviatingWithTildeInPath
    case .section(let section):
      title = section.title
      symbol = section.symbol
      count = badge(section) ?? 0
    }

    cell.iconWidth = 22
    cell.show(title: title)
    cell.show(icon: NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
    (cell.trailing as? NSTextField)?.stringValue = count.formatted()
    cell.trailing?.isHidden = count == 0
    return cell
  }

  override func menuItems(for row: ProjectsSidebarRow) -> [NSMenuItem] {
    guard case .project(let project) = row else { return [] }

    return projectMenu(project.project.path)
  }

  override func typeSelectTitle(of row: ProjectsSidebarRow) -> String? {
    guard case .project(let project) = row else { return nil }

    return project.project.name
  }

  override func open(_ row: ProjectsSidebarRow) {
    scopePath = nil
    section = nil

    if case .project(let project) = row { scopePath = project.project.path.path }

    if case .section(let picked) = row { section = picked }

    UserDefaults.standard.set(scopePath, forKey: Self.scopeKey)
    UserDefaults.standard.set(section?.rawValue, forKey: Self.sectionKey)
    onPick()
  }

  override func didToggle(_ row: ProjectsSidebarRow, isOpen: Bool) {
    showsProjects = isOpen
    UserDefaults.standard.set(isOpen, forKey: Self.showsProjectsKey)
  }
}
