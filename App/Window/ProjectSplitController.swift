import AppKit
import TheseusCore
import TheseusUI

/// A project window's content: the sidebar of sessions, files and the other lists, and a slot that holds the conversation on screen
/// and the Viewer over the bottom panel. Showing or hiding the sidebar is remembered for every window. The quick conversation has no sidebar.
final class ProjectSplitController: NSSplitViewController {
  private static let showsSidebarKey = "ShowsSidebar"
  private static let autosaveName = "ProjectPanels"
  private static let fullHeightSidebarKey = "FullHeightSidebar"
  /// View > Full-Height Sidebar: the sidebar runs up beside the window buttons, or the toolbar runs the full width above it.
  static var hasFullHeightSidebar: Bool { UserDefaults.standard.bool(forKey: fullHeightSidebarKey) }
  let state: ProjectWindowState
  var viewSettings: ProjectViewSettings { state.viewSettings }
  var container: SidebarContainer? { state.container }
  let slot: ConversationSlot
  private let sidebarItem: NSSplitViewItem?
  var isSidebarShown: Bool { sidebarItem?.isCollapsed == false }
  /// The sidebar and the conversation at their minimums, which is all that's left once the right panel collapses.
  var minimumWidth: Double { (sidebarItem.map { max(0, $0.minimumThickness) + splitView.dividerThickness } ?? 0) + ViewerSplit.conversationMinimum }
  /// The toolbar's uncommitted item put the changed files filter on, and takes it off again when it goes back to sessions.
  private var filteredByUncommitted = false
  private var collapseObservation: NSKeyValueObservation?

  init(state: ProjectWindowState, servers: WindowServers) {
    self.state = state
    slot = ConversationSlot(servers: servers)
    sidebarItem = state.container.map { NSSplitViewItem(sidebarWithViewController: $0) }
    super.init(nibName: nil, bundle: nil)
    let content = NSSplitViewItem(viewController: slot)
    content.canCollapseFromWindowResize = false

    if let sidebarItem {
      sidebarItem.canCollapseFromWindowResize = false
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
    // Covers View > Show Sidebar, the toolbar button and dragging the divider closed or open.
    collapseObservation = sidebarItem.observe(\.isCollapsed) { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self, let shows = self.sidebarItem.map({ !$0.isCollapsed }) else { return }

        UserDefaults.standard.set(shows, forKey: Self.showsSidebarKey)
        self.container?.setShown(shows)
      }
    }
  }

  /// View > Show Sidebar and the toolbar's sidebar button.
  override func toggleSidebar(_ sender: Any?) {
    guard let sidebarItem else { return }

    let shows = sidebarItem.isCollapsed
    sidebarItem.animator().isCollapsed = !shows
    // Before the animation ends, so a list shown by name can take the keyboard at once.
    container?.setShown(shows)
  }

  /// View > Full-Height Sidebar, for every project window.
  @objc func toggleFullHeightSidebar(_ sender: Any?) {
    UserDefaults.standard.set(!Self.hasFullHeightSidebar, forKey: Self.fullHeightSidebarKey)
    NSApp.windows.compactMap { $0.windowController as? ProjectWindowController }.forEach { $0.applySidebarLayout() }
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
    guard SidebarKind.builtIns.indices.contains(sender.tag) else { return }

    showSidebar(SidebarKind.builtIns[sender.tag])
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

    if item.action == #selector(showSidebarKind(_:)), SidebarKind.builtIns.indices.contains(item.tag) {
      let kind = SidebarKind.builtIns[item.tag]
      let menuItem = item as? NSMenuItem

      menuItem?.state = shows(kind) ? .on : .off
      // A list hidden from the picker leaves the View menu too, and so loses its shortcut.
      menuItem?.isHidden = SidebarSettings.shared.hiddenLists.contains(kind.key)
      return menuItem?.isHidden != true
    }

    if item.action == #selector(toggleSidebar(_:)), let sidebarItem {
      (item as? NSMenuItem)?.title = String(localized: sidebarItem.isCollapsed ? .menuViewShowSidebar : .menuViewHideSidebar)
      return true
    }

    return super.validateUserInterfaceItem(item)
  }
}
