import AppKit
import TheseusUI

/// How the Projects window's sidebar lists its rows, which the toolbar's picker switches.
enum ProjectsArrangement: String {
  /// Conversations, which opens onto the projects, then a row per section across every project.
  case sections
  /// A row per project, each opening onto its conversations and the sections it has things in.
  case projects
}

/// A Projects window sidebar row.
@MainActor
enum ProjectsSidebarRow {
  /// Conversations, which stands for every project's conversations.
  case all
  /// A project's conversations: a project under Conversations, or Conversations under a project.
  case project(ProjectConversations)
  /// A section across every project.
  case section(ProjectsSection)
  /// A project listed by itself, which only opens and closes.
  case folder(ProjectConversations)
  /// A section under a project.
  case projectSection(ProjectConversations, ProjectsSection)

  enum ID: Hashable {
    case all
    case project(String)
    case section(ProjectsSection)
    case folder(String)
    case projectSection(String, ProjectsSection)
  }

  var id: ID {
    switch self {
    case .all: .all
    case .project(let project): .project(project.project.path.path)
    case .section(let section): .section(section)
    case .folder(let project): .folder(project.project.path.path)
    case .projectSection(let project, let section): .projectSection(project.project.path.path, section)
    }
  }
}

/// The Projects window's sidebar, by section or by project. Picking a project's row narrows the table or the section's pane to it.
final class ProjectsSidebar: SidebarListController<ProjectsSidebarRow> {
  private static let arrangementKey = "ProjectsArrangement"
  private static let showsProjectsKey = "ProjectsShowsProjects"
  private static let openProjectsKey = "ProjectsOpenProjects"
  private static let scopeKey = "ProjectsScope"
  private static let sectionKey = "ProjectsSection"
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("ProjectsSidebarRow")
  private var projects: [ProjectConversations] = []
  private(set) var arrangement = UserDefaults.standard.string(forKey: arrangementKey).flatMap(ProjectsArrangement.init) ?? .sections
  /// Whether Conversations is open, which it is not at first.
  private var showsProjects = UserDefaults.standard.bool(forKey: showsProjectsKey)
  /// The paths of the projects open by project, none at first.
  private var openProjects = Set(UserDefaults.standard.stringArray(forKey: openProjectsKey) ?? [])
  /// The sections each project lists by project, by its path, as last listed.
  private var listedSections: [String: [ProjectsSection]] = [:]
  /// The path of the project picked, nil for Conversations or a section across every project.
  private(set) var scopePath = UserDefaults.standard.string(forKey: scopeKey)
  /// The section picked, nil for conversations.
  private(set) var section = UserDefaults.standard.string(forKey: sectionKey).flatMap(ProjectsSection.init)
  /// The pick changed.
  var onPick: () -> Void = {}
  /// A project row's context menu.
  var projectMenu: (URL) -> [NSMenuItem] = { _ in [] }
  /// How many things a section has in the project at the path, or in every project when nil. Nil for a section that counts nothing.
  var count: (ProjectsSection, String?) -> Int? = { _, _ in nil }

  /// The project picked, nil for every project's conversations or a section across them.
  var scope: ProjectConversations? { projects.first { $0.project.path.path == scopePath } }

  init() {
    super.init(label: String(localized: .projectsTitle), empty: "", headers: .open, opensOn: .selectionChange, id: \.id)
    outline.allowsEmptySelection = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsSidebar is built in code") }

  override func loadView() {
    super.loadView()
    outline.action = #selector(toggleClicked(_:))
  }

  /// Lists `projects` and selects the pick. A pick whose project is gone or hidden goes to Conversations, or by project to the first
  /// project's conversations.
  func show(_ projects: [ProjectConversations]) {
    self.projects = projects
    relist(animated: true)
    openRemembered()
    guard selectedRows.first?.id != place, !select(place, waits: false) else { return }

    if arrangement == .projects {
      // A project the user closed keeps its pick, with no row to show it.
      if let scopePath, projects.contains(where: { $0.project.path.path == scopePath }) { return }

      return pickFirstProject()
    }

    // A project under a closed Conversations has no row to select.
    scopePath = nil
    select(ProjectsSidebarRow.ID.all, waits: false)
  }

  /// Lists the rows again when a project's sections came or went, then shows every row's count. Run while observing, so the counts
  /// it reads are followed.
  func refresh() {
    defer { refreshCells() }
    guard arrangement == .projects else { return }

    let shown = Dictionary(projects.map { ($0.project.path.path, sections(in: $0.project.path.path)) }) { first, _ in first }

    if shown != listedSections { relist() }
  }

  /// The row picked.
  var place: ProjectsSidebarRow.ID {
    switch (scopePath, section) {
    case (let path?, let section?): .projectSection(path, section)
    case (nil, let section?): .section(section)
    case (let path?, nil): .project(path)
    case (nil, nil): .all
    }
  }

  /// Switches the arrangement, keeping a project's conversations picked. Any other pick goes to Conversations, or by project to the
  /// first project's conversations.
  func arrange(_ new: ProjectsArrangement) {
    guard new != arrangement else { return }

    setArrangement(new)

    if case .project(let path) = place, projects.contains(where: { $0.project.path.path == path }) { return go(to: place) }

    guard new == .projects else { return go(to: .all) }

    pickFirstProject()
  }

  /// Picks the row of `place`, as a click on it would, switching to the arrangement that lists it and opening the row it sits under. A
  /// project no longer listed picks Conversations, and a section its project no longer lists picks the project's conversations.
  func go(to place: ProjectsSidebarRow.ID) {
    switch place {
    case .all, .section: setArrangement(.sections)
    case .projectSection: setArrangement(.projects)
    case .project, .folder: break
    }

    var row = ProjectsSidebarRow.all

    if case .section(let picked) = place { row = .section(picked) }

    if case .project(let path) = place, let project = projects.first(where: { $0.project.path.path == path }) {
      row = .project(project)
      setOpen(true) { arrangement == .projects ? $0.id == .folder(path) : $0.id == .all }
    }

    if case .projectSection(let path, let picked) = place, let project = projects.first(where: { $0.project.path.path == path }) {
      setOpen(true) { $0.id == .folder(path) }
      row = sections(in: path).contains(picked) ? .projectSection(project, picked) : .project(project)
    }

    if arrangement == .projects, case .all = row { return pickFirstProject() }

    select(row.id, waits: false)
    open(row)
  }

  /// Picks `section`, in the project picked by project, else across every project.
  func pick(_ picked: ProjectsSection) {
    var target = ProjectsSidebarRow.ID.section(picked)

    if arrangement == .projects, let scopePath { target = .projectSection(scopePath, picked) }

    guard target != place else { return }

    go(to: target)
  }

  private func setArrangement(_ new: ProjectsArrangement) {
    guard new != arrangement else { return }

    arrangement = new
    UserDefaults.standard.set(new.rawValue, forKey: Self.arrangementKey)
    relist()
    openRemembered()
  }

  /// Opens the rows the user left open.
  private func openRemembered() {
    if arrangement == .sections, showsProjects { setOpen(true) { $0.id == .all } }

    guard arrangement == .projects else { return }

    setOpen(true) { row in
      guard case .folder(let project) = row else { return false }

      return openProjects.contains(project.project.path.path)
    }
  }

  /// Picks the first project's conversations, or nothing when no project lists.
  private func pickFirstProject() {
    guard let first = projects.first else {
      scopePath = nil
      section = nil
      return onPick()
    }

    let row = ProjectsSidebarRow.project(first)
    setOpen(true) { $0.id == .folder(first.project.path.path) }
    select(row.id, waits: false)
    open(row)
  }

  /// The sections a project lists by project: those with things in it, those that count nothing, and the one picked, which stays while
  /// it empties.
  private func sections(in path: String) -> [ProjectsSection] {
    ProjectsSection.allCases.filter { section in
      (path == scopePath && section == self.section) || count(section, path).map { $0 > 0 } ?? true
    }
  }

  override func sections() -> [Section] {
    guard arrangement == .sections else {
      listedSections = [:]
      return [Section(rows: projects.map(ProjectsSidebarRow.folder))]
    }

    let held = ProjectsSection.allCases.filter { !ProjectsSection.configuration.contains($0) }
    return [Section(rows: [.all] + held.map(ProjectsSidebarRow.section)), Section(String(localized: .projectsConfiguration), rows: ProjectsSection.configuration.map(ProjectsSidebarRow.section))]
  }

  override func children(of row: ProjectsSidebarRow) -> [ProjectsSidebarRow] {
    switch row {
    case .all:
      return projects.map(ProjectsSidebarRow.project)
    case .folder(let project):
      let listed = sections(in: project.project.path.path)
      listedSections[project.project.path.path] = listed
      return [.project(project)] + listed.map { .projectSection(project, $0) }
    case .project, .section, .projectSection:
      return []
    }
  }

  override func canSelect(_ row: ProjectsSidebarRow) -> Bool {
    guard case .folder = row else { return true }

    return false
  }

  /// A symbol, a title and how many things the row holds; zero shows no count, as in Mail.
  override func cell(for row: ProjectsSidebarRow, shown: NSView?) -> NSView? {
    switch row {
    case .all:
      outline.countCell(Self.cellIdentifier, shown: shown, title: String(localized: .projectsConversations), symbol: "tray.full", count: projects.reduce(0) { $0 + $1.sessions.count })
    case .project(let project) where arrangement == .projects:
      outline.countCell(Self.cellIdentifier, shown: shown, title: String(localized: .projectsConversations), symbol: "tray.full", count: project.sessions.count)
    case .project(let project):
      outline.countCell(Self.cellIdentifier, shown: shown, title: project.project.name, symbol: "folder", count: project.sessions.count, tip: (project.project.path.path as NSString).abbreviatingWithTildeInPath)
    case .folder(let project):
      outline.countCell(Self.cellIdentifier, shown: shown, title: project.project.name, symbol: "folder", count: 0, tip: (project.project.path.path as NSString).abbreviatingWithTildeInPath)
    case .section(let section):
      outline.countCell(Self.cellIdentifier, shown: shown, title: section.title, symbol: section.symbol, count: count(section, nil) ?? 0)
    case .projectSection(let project, let section):
      outline.countCell(Self.cellIdentifier, shown: shown, title: section.title, symbol: section.symbol, count: count(section, project.project.path.path) ?? 0)
    }
  }

  override func menuItems(for row: ProjectsSidebarRow) -> [NSMenuItem] {
    switch row {
    case .project(let project), .folder(let project): projectMenu(project.project.path)
    case .all, .section, .projectSection: []
    }
  }

  override func typeSelectTitle(of row: ProjectsSidebarRow) -> String? {
    switch row {
    case .folder(let project): project.project.name
    case .project(let project) where arrangement == .sections: project.project.name
    default: nil
    }
  }

  override func open(_ row: ProjectsSidebarRow) {
    scopePath = nil
    section = nil

    switch row {
    case .project(let project):
      scopePath = project.project.path.path
    case .section(let picked):
      section = picked
    case .projectSection(let project, let picked):
      scopePath = project.project.path.path
      section = picked
    case .all, .folder:
      break
    }

    UserDefaults.standard.set(scopePath, forKey: Self.scopeKey)
    UserDefaults.standard.set(section?.rawValue, forKey: Self.sectionKey)
    onPick()
  }

  override func didToggle(_ row: ProjectsSidebarRow, isOpen: Bool) {
    if case .all = row {
      showsProjects = isOpen
      UserDefaults.standard.set(isOpen, forKey: Self.showsProjectsKey)
    }

    guard case .folder(let project) = row else { return }

    if isOpen { openProjects.insert(project.project.path.path) } else { openProjects.remove(project.project.path.path) }

    UserDefaults.standard.set(Array(openProjects), forKey: Self.openProjectsKey)
  }

  /// A click on a project listed by itself opens or closes it, since it can't be picked. Its disclosure triangle does that itself.
  @objc private func toggleClicked(_ sender: Any?) {
    let clicked = outline.clickedRow
    guard case .folder = row(at: clicked), let item = outline.item(atRow: clicked), let event = NSApp.currentEvent else { return }
    guard !outline.frameOfOutlineCell(atRow: clicked).contains(outline.convert(event.locationInWindow, from: nil)) else { return }

    if outline.isItemExpanded(item) { outline.animator().collapseItem(item) } else { outline.animator().expandItem(item) }
  }
}
