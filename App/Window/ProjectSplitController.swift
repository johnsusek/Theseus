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
  private struct SidebarColumns {
    let projects: ProjectsPanel
    let projectItem: NSSplitViewItem
    let listItem: NSSplitViewItem
    let listView: NSBox

    init(projects: ProjectsPanel) {
      self.projects = projects
      listView = NSBox()
      listView.boxType = .custom
      listView.borderWidth = 0
      listView.titlePosition = .noTitle
      listView.contentViewMargins = .zero
      listView.fillColor = .controlBackgroundColor

      let controller = NSViewController()
      controller.view = listView
      projectItem = NSSplitViewItem(sidebarWithViewController: projects)
      listItem = NSSplitViewItem(contentListWithViewController: controller)
      projectItem.minimumThickness = 150
      projectItem.maximumThickness = 320
      projectItem.canCollapseFromWindowResize = false
      projectItem.holdingPriority = .defaultLow + 20
      // Fits the toolbar's list section (Back, Forward and the optional sort and filter).
      listItem.minimumThickness = 220
      listItem.maximumThickness = 440
      listItem.canCollapseFromWindowResize = false
      listItem.holdingPriority = .defaultLow + 10
    }
  }

  @ObservationIgnored private let columns: SidebarColumns?
  private(set) var state: ProjectWindowState
  var projects: ProjectsPanel? { columns?.projects }
  var viewSettings: ProjectViewSettings { state.viewSettings }
  var container: SidebarContainer? { state.container }
  var isListShown: Bool { columns?.listItem.isCollapsed == false }
  @ObservationIgnored let slot: ConversationSlot
  /// The first window's columns start 200 and 300 points wide once the split view has a width; later ones take the last widths set.
  @ObservationIgnored private var placesColumns = !UserDefaults.standard.bool(forKey: ProjectSplitController.placedColumnsKey)
  /// The toolbar's uncommitted item put the changed files filter on, and takes it off again when it goes back to sessions.
  @ObservationIgnored private var filteredByUncommitted = false
  init(projects: ProjectsPanel?, state: ProjectWindowState, servers: WindowServers, runner: PreviewServers) {
    columns = projects.map(SidebarColumns.init)
    self.state = state
    slot = ConversationSlot(servers: servers, runner: runner)
    super.init(nibName: nil, bundle: nil)
    let content = NSSplitViewItem(viewController: slot)
    content.canCollapseFromWindowResize = false

    if let columns {
      // The projects column fills the height under the toolbar, but the list and conversation start below it.
      columns.projectItem.allowsFullHeightLayout = true
      columns.listItem.automaticallyAdjustsSafeAreaInsets = false
      content.automaticallyAdjustsSafeAreaInsets = false
      holdCurrentList()
      splitViewItems = [columns.projectItem, columns.listItem]
    }

    addSplitViewItem(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectSplitController is built in code") }

  private func holdCurrentList() {
    guard let columns, let container else { return }

    columns.listItem.viewController.addChild(container)
    columns.listView.contentView = container.view
  }

  func show(_ state: ProjectWindowState) {
    self.state.setParked(true)
    container?.removeFromParent()
    filteredByUncommitted = false
    self.state = state
    holdCurrentList()
    state.setParked(false)
    projects?.current = state.project
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    guard let columns else { return }

    splitView.autosaveName = Self.autosaveName
    columns.projectItem.isCollapsed = !(UserDefaults.standard.object(forKey: Self.showsProjectsKey) as? Bool ?? true)
    columns.listItem.isCollapsed = !(UserDefaults.standard.object(forKey: Self.showsListKey) as? Bool ?? true)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    guard columns != nil, placesColumns, splitView.bounds.width > 0 else { return }

    placesColumns = false
    UserDefaults.standard.set(true, forKey: Self.placedColumnsKey)
    splitView.setPosition(200, ofDividerAt: 0)
    splitView.setPosition(500, ofDividerAt: 1)
  }

  /// View > Show Sidebar and the toolbar's sidebar button: the projects column.
  override func toggleSidebar(_ sender: Any?) {
    guard let item = columns?.projectItem else { return }

    UserDefaults.standard.set(item.isCollapsed, forKey: Self.showsProjectsKey)
    item.animator().isCollapsed = !item.isCollapsed
  }

  /// View > Show List: the list column.
  @objc func toggleList(_ sender: Any?) {
    guard let item = columns?.listItem else { return }

    UserDefaults.standard.set(item.isCollapsed, forKey: Self.showsListKey)
    item.animator().isCollapsed = !item.isCollapsed
  }

  func shows(_ kind: SidebarKind) -> Bool { isListShown && container?.kind == kind }

  /// Shows `kind`'s list, opening the sidebar first when it is closed.
  func showSidebar(_ kind: SidebarKind) {
    guard let container else { return }

    if !isListShown { toggleList(nil) }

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
    guard container != nil else { return }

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
    guard container != nil else { return }

    filteredByUncommitted = false
    viewSettings.changedFilesOnly.toggle()
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    let sidebarActions = [#selector(toggleSidebar(_:)), #selector(showSidebarKind(_:)), #selector(showUncommitted(_:)), #selector(toggleList(_:)), #selector(toggleChangedFiles(_:))]

    if columns == nil, let action = item.action, sidebarActions.contains(action) { return false }

    if item.action == #selector(showTranscriptLevel(_:)) {
      (item as? NSMenuItem)?.state = item.tag == viewSettings.transcriptLevel.rawValue ? .on : .off
      return true
    }

    if item.action == #selector(toggleChangedFiles(_:)) {
      (item as? NSMenuItem)?.state = viewSettings.changedFilesOnly ? .on : .off
      return shows(.files)
    }

    if item.action == #selector(toggleList(_:)), let columns {
      (item as? NSMenuItem)?.title = String(localized: columns.listItem.isCollapsed ? .menuViewShowList : .menuViewHideList)
      return true
    }

    if item.action == #selector(showSidebarKind(_:)) {
      (item as? NSMenuItem)?.state = shows(SidebarKind(rawValue: item.tag) ?? .sessions) ? .on : .off
      return true
    }

    if item.action == #selector(toggleSidebar(_:)), let columns {
      (item as? NSMenuItem)?.title = String(localized: columns.projectItem.isCollapsed ? .menuViewShowSidebar : .menuViewHideSidebar)
      return true
    }

    return super.validateUserInterfaceItem(item)
  }
}
