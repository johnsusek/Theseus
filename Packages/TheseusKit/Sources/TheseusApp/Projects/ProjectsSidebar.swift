import AppKit
import TheseusCore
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

/// The Projects window's sidebar, by section or by project, over a bar that filters, sorts and groups its projects. Picking a project's
/// row narrows the table or the section's pane to it. A pick the filter hides stays picked, with no row to show it.
final class ProjectsSidebar: SidebarListController<ProjectsSidebarRow> {
  private static let arrangementKey = "ProjectsArrangement"
  private static let showsProjectsKey = "ProjectsShowsProjects"
  private static let openProjectsKey = "ProjectsOpenProjects"
  private static let scopeKey = "ProjectsScope"
  private static let sectionKey = "ProjectsSection"
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("ProjectsSidebarRow")
  let bar = SidebarFilterBar(newTitle: String(localized: .projectsNew), action: #selector(AppActions.newProject(_:)))
  /// Every project, whatever the filter leaves out.
  private var projects: [ProjectConversations] = []
  /// The projects the date filter keeps, in the order and groups they list in.
  private var list = projectsList([], style: ProjectsListStyle(), now: .now)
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

  /// The text in the bar, which narrows the projects by name. While there is any, Conversations opens to show the matches.
  override var query: String {
    didSet {
      guard query != oldValue, arrangement == .sections else { return }

      if !query.isEmpty { setOpen(true) { $0.id == .all } }

      // Conversations stays open over a project picked under it.
      if query.isEmpty, !showsProjects, scopePath == nil { setOpen(false) { $0.id == .all } }

      highlightPick()
    }
  }

  init() {
    super.init(label: String(localized: .projectsTitle), empty: "", headers: .open, opensOn: .selectionChange, below: bar, id: \.id)
    bar.onQuery = { [unowned self] in query = $0 }
    bar.onCommand = { [unowned self] command in
      guard command == #selector(NSResponder.moveDown(_:)) else { return false }

      focus()
      return true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsSidebar is built in code") }

  override func loadView() {
    super.loadView()
    outline.action = #selector(toggleClicked(_:))
  }

  /// Lists `projects` as `list` has them and selects the pick. A pick whose project is gone goes to Conversations, or by project to
  /// the first project's conversations.
  func show(_ projects: [ProjectConversations], list: ProjectsList) {
    self.projects = projects
    self.list = list
    relist(animated: true)
    openRemembered()
    guard !highlightPick() else { return }

    if let scopePath, projects.contains(where: { $0.project.path.path == scopePath }) {
      // A project the user closed or the filter hides keeps its pick, with no row to show it.
      if arrangement == .projects || !shownProjects.contains(where: { $0.project.path.path == scopePath }) { return }
    }

    guard arrangement == .sections else { return pickFirstProject() }

    // A project under a closed Conversations has no row to select.
    scopePath = nil
    highlightPick()
  }

  /// Whether the project's name contains the bar's text.
  private func matches(_ project: ProjectConversations) -> Bool { query.isEmpty || project.project.name.localizedStandardContains(query) }

  /// The groups narrowed to projects that match, which only list by project.
  private var shownGroups: [ProjectsListGroup] { list.groups.map { ProjectsListGroup(title: $0.title, projects: $0.projects.filter(matches)) } }

  /// The projects that match, in the order they list.
  private var shownProjects: [ProjectConversations] { arrangement == .sections ? list.projects.filter(matches) : shownGroups.flatMap(\.projects) }

  override func relist(animated: Bool = false) {
    super.relist(animated: animated)
    highlightPick()
  }

  /// Selects the row picked, or none while the filter or a closed row hides it. Returns whether the row shows.
  @discardableResult
  private func highlightPick() -> Bool {
    let shows = selectedRows.first?.id == place || select(place, waits: false)
    // An outline that must have a selection would highlight another row in place of a hidden pick.
    outline.allowsEmptySelection = !shows

    if !shows { outline.deselectAll(nil) }

    return shows
  }

  /// Lists the rows again when a project's sections came or went, then shows every row's count. Run while observing, so the counts
  /// it reads are followed.
  func refresh() {
    defer { refreshCells() }
    guard arrangement == .projects else { return }

    let shown = Dictionary(shownProjects.map { ($0.project.path.path, sections(in: $0.project.path.path)) }) { first, _ in first }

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

    // The bar's text may have come or gone while by project, where Conversations doesn't list.
    if new == .sections { setOpen(showsProjects || !query.isEmpty) { $0.id == .all } }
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

  /// Picks the first project's conversations, one the filter keeps if any, or nothing with no projects.
  private func pickFirstProject() {
    guard let first = shownProjects.first ?? projects.first else {
      scopePath = nil
      section = nil
      return onPick()
    }

    setOpen(true) { $0.id == .folder(first.project.path.path) }
    open(.project(first))
  }

  /// The sections a project lists by project: those with things in it, those that count nothing, and the one picked, which stays while
  /// it empties. A project made by name alone has no servers or tasks.
  private func sections(in path: String) -> [ProjectsSection] {
    let hidesRun = isFolderless(URL(filePath: path))

    return ProjectsSection.allCases.filter { section in
      !(section == .run && hidesRun) && ((path == scopePath && section == self.section) || count(section, path).map { $0 > 0 } ?? true)
    }
  }

  override func sections() -> [Section] {
    listedSections = [:]
    guard arrangement == .sections else { return shownGroups.map { Section($0.title, rows: $0.projects.map(ProjectsSidebarRow.folder)) } }

    let held = ProjectsSection.allCases.filter { !ProjectsSection.configuration.contains($0) }
    return [Section(rows: [.all] + held.map(ProjectsSidebarRow.section)), Section(String(localized: .projectsConfiguration), rows: ProjectsSection.configuration.map(ProjectsSidebarRow.section))]
  }

  override func children(of row: ProjectsSidebarRow) -> [ProjectsSidebarRow] {
    switch row {
    case .all:
      return shownProjects.map(ProjectsSidebarRow.project)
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
      outline.countCell(Self.cellIdentifier, shown: shown, title: project.project.name, symbol: Self.symbol(of: project), count: project.sessions.count, tip: projectTip(project.project.path))
    case .folder(let project):
      outline.countCell(Self.cellIdentifier, shown: shown, title: project.project.name, symbol: Self.symbol(of: project), count: 0, tip: projectTip(project.project.path))
    case .section(let section):
      outline.countCell(Self.cellIdentifier, shown: shown, title: section.title, symbol: section.symbol, count: count(section, nil) ?? 0)
    case .projectSection(let project, let section):
      outline.countCell(Self.cellIdentifier, shown: shown, title: section.title, symbol: section.symbol, count: count(section, project.project.path.path) ?? 0)
    }
  }

  private static func symbol(of project: ProjectConversations) -> String { isFolderless(project.project.path) ? "briefcase" : "folder" }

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

    highlightPick()
    UserDefaults.standard.set(scopePath, forKey: Self.scopeKey)
    UserDefaults.standard.set(section?.rawValue, forKey: Self.sectionKey)
    onPick()
  }

  override func didToggle(_ row: ProjectsSidebarRow, isOpen: Bool) {
    // The pick's row may be back.
    if isOpen { highlightPick() }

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
