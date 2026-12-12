import AppKit
import TheseusCore

/// A project window's content, in Mail's columns: the projects, the list of sessions or files for the project on screen, and a slot
/// that holds the conversation on screen and the Viewer over the bottom panel. A project switch parks the list and shows the new project's in the same column.
/// The sidebar toggle shows or hides the projects column, as Mail's does its mailboxes, and View > Show List the list column; both
/// are remembered for every window. A window too narrow for everything hides the Viewer, and widening
/// brings it back; the columns and the conversation stay.
@Observable
final class ProjectSplitController: NSSplitViewController {
  private static let showsProjectsKey = "ShowsProjects"
  private static let showsListKey = "ShowsList"
  private static let autosaveName = "ProjectColumns"
  private static let placedColumnsKey = "PlacedColumns"
  @ObservationIgnored let projects: ProjectsPanel
  private(set) var state: ProjectWindowState
  var viewSettings: ProjectViewSettings { state.viewSettings }
  var uncommitted: UncommittedFiles { state.uncommitted }
  var container: SidebarContainer { state.container }
  var sidebar: SessionSidebar { container.sessions }
  @ObservationIgnored let slot: ConversationSlot
  @ObservationIgnored let projectsItem: NSSplitViewItem
  @ObservationIgnored let listItem: NSSplitViewItem
  @ObservationIgnored let contentItem: NSSplitViewItem
  /// The list column, white like Mail's message list, under lists that draw no background of their own.
  @ObservationIgnored private let listColumn = NSBox()
  /// The first window's columns start 200 and 300 points wide once the split view has a width; later ones take the last widths set.
  @ObservationIgnored private var placesColumns = !UserDefaults.standard.bool(forKey: ProjectSplitController.placedColumnsKey)
  /// The toolbar's uncommitted item put the changed files filter on, and takes it off again when it goes back to sessions.
  @ObservationIgnored private var filteredByUncommitted = false
  /// The quick conversation has the slot alone.
  @ObservationIgnored let hasSidebar: Bool

  init(projects: ProjectsPanel, state: ProjectWindowState, servers: WindowServers, runner: PreviewServers, hasSidebar: Bool) {
    self.projects = projects
    self.state = state
    self.hasSidebar = hasSidebar
    slot = ConversationSlot(servers: servers, runner: runner)
    let column = NSViewController()
    column.view = listColumn
    projectsItem = NSSplitViewItem(sidebarWithViewController: projects)
    listItem = NSSplitViewItem(contentListWithViewController: column)
    contentItem = NSSplitViewItem(viewController: slot)
    super.init(nibName: nil, bundle: nil)
    listColumn.boxType = .custom
    listColumn.borderWidth = 0
    listColumn.titlePosition = .noTitle
    listColumn.contentViewMargins = .zero
    listColumn.fillColor = .controlBackgroundColor
    hold(container)
    projectsItem.minimumThickness = 150
    projectsItem.maximumThickness = 320
    // Fits the toolbar's list section (Back, Forward and the optional sort and filter).
    listItem.minimumThickness = 220
    listItem.maximumThickness = 440
    // The slot's Viewer collapses for a narrow window on its own; the holding priority gives a wider window to the slot.
    for item in [projectsItem, listItem, contentItem] { item.canCollapseFromWindowResize = false }

    projectsItem.holdingPriority = .defaultLow + 20
    listItem.holdingPriority = .defaultLow + 10

    if hasSidebar { splitViewItems = [projectsItem, listItem] }

    addSplitViewItem(contentItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectSplitController is built in code") }

  private func hold(_ container: SidebarContainer) {
    listItem.viewController.addChild(container)
    listColumn.contentView = container.view
  }

  func show(_ state: ProjectWindowState) {
    self.state.setParked(true)
    container.removeFromParent()
    filteredByUncommitted = false
    self.state = state
    hold(container)
    state.setParked(false)
    projects.current = state.project
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    guard hasSidebar else { return }

    splitView.autosaveName = Self.autosaveName
    projectsItem.isCollapsed = !(UserDefaults.standard.object(forKey: Self.showsProjectsKey) as? Bool ?? true)
    listItem.isCollapsed = !(UserDefaults.standard.object(forKey: Self.showsListKey) as? Bool ?? true)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    guard hasSidebar, placesColumns, splitView.bounds.width > 0 else { return }

    placesColumns = false
    UserDefaults.standard.set(true, forKey: Self.placedColumnsKey)
    splitView.setPosition(200, ofDividerAt: 0)
    splitView.setPosition(500, ofDividerAt: 1)
  }

  /// View > Show Sidebar and the toolbar's sidebar button: the projects column.
  override func toggleSidebar(_ sender: Any?) {
    guard hasSidebar else { return }

    UserDefaults.standard.set(projectsItem.isCollapsed, forKey: Self.showsProjectsKey)
    projectsItem.animator().isCollapsed = !projectsItem.isCollapsed
  }

  /// View > Show List: the list column.
  @objc func toggleList(_ sender: Any?) {
    guard hasSidebar else { return }

    UserDefaults.standard.set(listItem.isCollapsed, forKey: Self.showsListKey)
    listItem.animator().isCollapsed = !listItem.isCollapsed
  }

  func shows(_ kind: SidebarKind) -> Bool { hasSidebar && !listItem.isCollapsed && container.kind == kind }

  /// Shows `kind`'s list, opening the sidebar first when it is closed.
  func showSidebar(_ kind: SidebarKind) {
    guard hasSidebar else { return }

    if listItem.isCollapsed { toggleList(nil) }

    if kind == .sessions, filteredByUncommitted {
      viewSettings.changedFilesOnly = false
      filteredByUncommitted = false
    }

    container.show(kind)
  }

  /// View > Sessions, Files and Triggers.
  @objc func showSidebarKind(_ sender: NSMenuItem) {
    guard let kind = SidebarKind(rawValue: sender.tag) else { return }

    showSidebar(kind)
  }

  /// The toolbar's uncommitted item: the files narrowed to the changed ones, or back to sessions when they already show. Going back
  /// takes the filter off again unless the user put it on.
  @objc func showUncommitted(_ sender: Any?) {
    if shows(.files), viewSettings.changedFilesOnly { return showSidebar(.sessions) }

    if !viewSettings.changedFilesOnly {
      viewSettings.changedFilesOnly = true
      filteredByUncommitted = true
    }

    showSidebar(.files)
  }

  /// View > Transcript, for every conversation in the project without a level of its own from the prompt row.
  @objc func showTranscriptLevel(_ sender: NSMenuItem) {
    guard let level = TranscriptLevel(rawValue: sender.tag) else { return }

    viewSettings.transcriptLevel = level
  }

  /// Narrows the files sidebar to the files git has changes to, or shows every file again.
  @objc func toggleChangedFiles(_ sender: Any?) {
    filteredByUncommitted = false
    viewSettings.changedFilesOnly.toggle()
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    let sidebarActions = [#selector(toggleSidebar(_:)), #selector(showSidebarKind(_:)), #selector(showUncommitted(_:)), #selector(toggleList(_:)), #selector(toggleChangedFiles(_:))]

    if !hasSidebar, let action = item.action, sidebarActions.contains(action) { return false }

    if item.action == #selector(showTranscriptLevel(_:)) {
      (item as? NSMenuItem)?.state = item.tag == viewSettings.transcriptLevel.rawValue ? .on : .off
      return true
    }

    if item.action == #selector(toggleChangedFiles(_:)) {
      (item as? NSMenuItem)?.state = viewSettings.changedFilesOnly ? .on : .off
      return shows(.files)
    }

    if item.action == #selector(toggleList(_:)) {
      (item as? NSMenuItem)?.title = String(localized: listItem.isCollapsed ? .menuViewShowList : .menuViewHideList)
      return true
    }

    if item.action == #selector(showSidebarKind(_:)) {
      (item as? NSMenuItem)?.state = shows(SidebarKind(rawValue: item.tag) ?? .sessions) ? .on : .off
      return true
    }

    if item.action == #selector(toggleSidebar(_:)) {
      (item as? NSMenuItem)?.title = String(localized: projectsItem.isCollapsed ? .menuViewShowSidebar : .menuViewHideSidebar)
      return true
    }

    return super.validateUserInterfaceItem(item)
  }
}
