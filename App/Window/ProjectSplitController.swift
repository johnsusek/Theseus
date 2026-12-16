import AppKit
import TheseusCore

/// A project window's content: the sidebar of sessions, files and the other lists, and a slot that holds the conversation on screen
/// and the Viewer over the bottom panel. Showing or hiding the sidebar is remembered for every window. A window too narrow for
/// everything hides the Viewer, and widening brings it back; the sidebar and the conversation stay. The quick conversation has no sidebar.
final class ProjectSplitController: NSSplitViewController {
  private static let showsSidebarKey = "ShowsSidebar"
  private static let autosaveName = "ProjectPanels"
  private static let placedSidebarKey = "PlacedSidebar"
  private static let fullHeightSidebarKey = "FullHeightSidebar"
  /// View > Full-Height Sidebar: the sidebar runs up beside the window buttons, or the toolbar runs the full width above it.
  static var hasFullHeightSidebar: Bool { UserDefaults.standard.bool(forKey: fullHeightSidebarKey) }
  let state: ProjectWindowState
  var viewSettings: ProjectViewSettings { state.viewSettings }
  var container: SidebarContainer? { state.container }
  let slot: ConversationSlot
  private let sidebarItem: NSSplitViewItem?
  var isSidebarShown: Bool { sidebarItem?.isCollapsed == false }
  /// The first window's sidebar starts 300 points wide once the split view has a width; later ones take the last width set.
  private var placesSidebar = !UserDefaults.standard.bool(forKey: ProjectSplitController.placedSidebarKey)
  /// The toolbar's uncommitted item put the changed files filter on, and takes it off again when it goes back to sessions.
  private var filteredByUncommitted = false

  init(state: ProjectWindowState, servers: WindowServers) {
    self.state = state
    slot = ConversationSlot(servers: servers)
    sidebarItem = state.container.map { NSSplitViewItem(sidebarWithViewController: $0) }
    super.init(nibName: nil, bundle: nil)
    let content = NSSplitViewItem(viewController: slot)
    content.canCollapseFromWindowResize = false

    if let sidebarItem {
      // Fits the full-height sidebar's toolbar section (window buttons, toggle, and the optional sort menu), which AppKit
      // otherwise sends to the overflow menu when the sidebar collapses.
      sidebarItem.minimumThickness = 220
      sidebarItem.maximumThickness = 440
      // The slot's Viewer collapses for a narrow window on its own; the holding priority gives a wider window to the slot.
      sidebarItem.canCollapseFromWindowResize = false
      sidebarItem.holdingPriority = .defaultLow + 10
      sidebarItem.allowsFullHeightLayout = Self.hasFullHeightSidebar
      sidebarItem.automaticallyAdjustsSafeAreaInsets = false
      content.automaticallyAdjustsSafeAreaInsets = false
      addSplitViewItem(sidebarItem)
    }

    addSplitViewItem(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectSplitController is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    guard let sidebarItem else { return }

    splitView.autosaveName = Self.autosaveName
    sidebarItem.isCollapsed = !(UserDefaults.standard.object(forKey: Self.showsSidebarKey) as? Bool ?? true)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    guard sidebarItem != nil, placesSidebar, splitView.bounds.width > 0 else { return }

    placesSidebar = false
    UserDefaults.standard.set(true, forKey: Self.placedSidebarKey)
    splitView.setPosition(300, ofDividerAt: 0)
  }

  /// View > Show Sidebar and the toolbar's sidebar button.
  override func toggleSidebar(_ sender: Any?) {
    guard let sidebarItem else { return }

    let shows = sidebarItem.isCollapsed
    UserDefaults.standard.set(shows, forKey: Self.showsSidebarKey)
    sidebarItem.animator().isCollapsed = !shows
    container?.setShown(shows)
  }

  /// View > Full-Height Sidebar, for every project window.
  @objc func toggleFullHeightSidebar(_ sender: Any?) {
    UserDefaults.standard.set(!Self.hasFullHeightSidebar, forKey: Self.fullHeightSidebarKey)
    NSApp.windows.compactMap { $0.windowController as? ProjectWindowController }.forEach { $0.applySidebarLayout() }
  }

  /// Shows or hides the sidebar as `other` does, at its width.
  func matchSidebar(of other: ProjectSplitController) {
    guard let sidebarItem, let otherItem = other.sidebarItem else { return }

    sidebarItem.isCollapsed = otherItem.isCollapsed
    container?.setShown(!otherItem.isCollapsed)
    guard !otherItem.isCollapsed else { return }

    splitView.layoutSubtreeIfNeeded()
    splitView.setPosition(otherItem.viewController.view.frame.width, ofDividerAt: 0)
  }

  /// Matches the sidebar to View > Full-Height Sidebar.
  func layOutSidebar() { sidebarItem?.allowsFullHeightLayout = Self.hasFullHeightSidebar }

  func shows(_ kind: SidebarKind) -> Bool { isSidebarShown && container?.kind == kind }

  /// Shows `kind`'s list, opening the sidebar first when it is closed.
  func showSidebar(_ kind: SidebarKind) {
    guard let container else { return }

    if kind == .sessions, filteredByUncommitted {
      viewSettings.changedFilesOnly = false
      filteredByUncommitted = false
    }

    let opensSidebar = !isSidebarShown
    container.show(kind)

    if opensSidebar {
      toggleSidebar(nil)
      container.focus()
    }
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
    let sidebarActions = [#selector(toggleSidebar(_:)), #selector(toggleFullHeightSidebar(_:)), #selector(showSidebarKind(_:)), #selector(showUncommitted(_:)), #selector(toggleChangedFiles(_:))]

    if sidebarItem == nil, let action = item.action, sidebarActions.contains(action) { return false }

    if item.action == #selector(showTranscriptLevel(_:)) {
      (item as? NSMenuItem)?.state = item.tag == viewSettings.transcriptLevel.rawValue ? .on : .off
      return true
    }

    if item.action == #selector(toggleFullHeightSidebar(_:)) {
      (item as? NSMenuItem)?.state = Self.hasFullHeightSidebar ? .on : .off
      return true
    }

    if item.action == #selector(toggleChangedFiles(_:)) {
      (item as? NSMenuItem)?.state = viewSettings.changedFilesOnly ? .on : .off
      return shows(.files)
    }

    if item.action == #selector(showSidebarKind(_:)) {
      (item as? NSMenuItem)?.state = shows(SidebarKind(rawValue: item.tag) ?? .sessions) ? .on : .off
      return true
    }

    if item.action == #selector(toggleSidebar(_:)), let sidebarItem {
      (item as? NSMenuItem)?.title = String(localized: sidebarItem.isCollapsed ? .menuViewShowSidebar : .menuViewHideSidebar)
      return true
    }

    return super.validateUserInterfaceItem(item)
  }
}
