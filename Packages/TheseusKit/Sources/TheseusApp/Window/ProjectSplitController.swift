import AppKit
import ClaudeWorkspace
import TheseusCore

/// A project window's content: the sidebar of sessions, files and the other lists, and a slot that holds the conversation on screen
/// and the Viewer over the bottom panel. The quick conversation has no sidebar. With the sidebar detached, its column stays
/// collapsed and its lists show in windows of their own while those follow this window.
final class ProjectSplitController: NSSplitViewController {
  private static let autosaveName = "ProjectPanels"
  let state: ProjectWindowState
  var container: SidebarContainer? { state.container }
  let slot: ConversationSlot
  private let sidebarItem: NSSplitViewItem?
  /// The sidebar lists' own windows, for project windows.
  private weak var sidebarWindows: SidebarWindows?
  /// The lists show in windows of their own.
  private var inWindows: Bool { sidebarWindows?.isEnabled == true }
  /// The sidebar shows, in its column or as at least one list's window.
  var isSidebarShown: Bool {
    guard let sidebarWindows, inWindows else { return sidebarItem?.isCollapsed == false }

    return sidebarWindows.isShown && sidebarWindows.followed?.split === self
  }
  /// The sidebar column is open, or was when its lists moved to windows, and opens again when they come back.
  var showsSidebarPanel: Bool
  /// The sidebar and the conversation at their minimums, which is all that's left once the right panel collapses.
  var minimumWidth: Double { ((inWindows ? nil : sidebarItem).map { max(0, $0.minimumThickness) + splitView.dividerThickness } ?? 0) + ViewerSplit.conversationMinimum }
  private var collapseObservation: NSKeyValueObservation?
  /// Runs when the sidebar shows or hides, by a command or a divider drag.
  var onSidebarShownChange: () -> Void = {}

  init(state: ProjectWindowState, servers: WindowServers, workspace: Workspace, showsSidebar: Bool, sidebarWindows: SidebarWindows?) {
    self.state = state
    showsSidebarPanel = showsSidebar
    self.sidebarWindows = sidebarWindows
    slot = ConversationSlot(servers: servers, workspace: workspace, project: state.project)
    sidebarItem = state.container.map { NSSplitViewItem(sidebarWithViewController: $0) }
    super.init(nibName: nil, bundle: nil)
    let content = NSSplitViewItem(viewController: slot)
    content.canCollapseFromWindowResize = false

    if let sidebarItem {
      sidebarItem.canCollapseFromWindowResize = false
      // The toolbar's separator tracking the sidebar lays it out under the toolbar either way; saying so gives it the toolbar's top inset.
      sidebarItem.allowsFullHeightLayout = true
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
    sidebarItem.isCollapsed = inWindows || !showsSidebarPanel

    // Covers View > Show Sidebar, the toolbar button and dragging the divider closed or open.
    collapseObservation = sidebarItem.observe(\.isCollapsed) { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self, let shows = self.sidebarItem.map({ !$0.isCollapsed }) else { return }

        if !self.inWindows {
          self.showsSidebarPanel = shows
          self.container?.setShown(shows)
        }

        self.onSidebarShownChange()
      }
    }
  }

  /// Opens or closes the sidebar's column as it was left, or collapses it while the lists show in windows.
  func placeSidebar() {
    guard let sidebarItem, let container else { return }

    let shows = !inWindows && showsSidebarPanel
    sidebarItem.isCollapsed = !shows
    container.setShown(shows)

    view.window?.contentMinSize.width = minimumWidth
  }

  /// The collapsed column's divider takes no drags while the lists show in windows, so it can't be dragged open.
  override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
    guard !inWindows else { return .zero }

    return super.splitView(splitView, effectiveRect: proposedEffectiveRect, forDrawnRect: drawnRect, ofDividerAt: dividerIndex)
  }

  /// View > Show Sidebar and the toolbar's sidebar button.
  override func toggleSidebar(_ sender: Any?) {
    if let sidebarWindows, inWindows {
      // Only the followed window hides the lists' windows; show_pane for another window's conversation opens them.
      guard isSidebarShown || !sidebarWindows.isShown else { return sidebarWindows.bringForward() }

      return sidebarWindows.toggle()
    }

    guard let sidebarItem else { return }

    let shows = sidebarItem.isCollapsed
    sidebarItem.animator().isCollapsed = !shows
    // Before the animation ends, so a list shown by name can take the keyboard at once.
    container?.setShown(shows)
  }

  /// `kind`'s list is on screen, in the sidebar or in a window of its own.
  func shows(_ kind: SidebarKind) -> Bool { state.shownLists.contains(kind) }

  /// Shows `kind`'s list, opening the sidebar first when it is closed. The window the list shows in comes in front with the keyboard when
  /// `takesKeyboard`.
  func showSidebar(_ kind: SidebarKind, takesKeyboard: Bool = true) {
    guard let container, kind != .run || !state.isFolderless else { return }

    if let sidebarWindows, inWindows {
      sidebarWindows.reveal(kind, takesKeyboard: takesKeyboard)
      return container.pane(kind).list.focus()
    }

    // The keyboard can be in the Viewer's own window, in front of this one.
    if takesKeyboard { view.window?.makeKeyAndOrderFront(nil) }

    let opensSidebar = !isSidebarShown
    container.show(kind)

    if opensSidebar {
      toggleSidebar(nil)
      container.pane(kind).list.focus()
    }
  }

  /// Takes `kind`'s list off screen: closes its window, or the sidebar that shows it.
  func closeSidebar(_ kind: SidebarKind) {
    if let sidebarWindows, inWindows { sidebarWindows.close(kind) } else { toggleSidebar(nil) }
  }

  /// View > Sessions, Files and Triggers. A list whose own window has the keyboard closes.
  @objc func showSidebarKind(_ sender: NSMenuItem) {
    guard SidebarKind.allCases.indices.contains(sender.tag) else { return }

    let kind = SidebarKind.allCases[sender.tag]
    let hasKeyboard = inWindows && container?.pane(kind).holdsKeyboard == true

    if hasKeyboard { closeSidebar(kind) } else { showSidebar(kind) }
  }

  /// View > Transcript, for every conversation in the project without a level of its own from the prompt row.
  @objc func showTranscriptLevel(_ sender: NSMenuItem) {
    guard let level = TranscriptLevel(rawValue: sender.tag) else { return }

    state.projectState.transcriptLevel = level
  }

  /// Narrows the files sidebar to the files git has changes to, or shows every file again.
  @objc func toggleChangedFiles(_ sender: Any?) {
    guard container != nil, !state.isFolderless else { return }

    state.projectState.changedFilesOnly.toggle()
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    let sidebarActions = [#selector(toggleSidebar(_:)),#selector(showSidebarKind(_:)), #selector(toggleChangedFiles(_:))]

    if sidebarItem == nil, let action = item.action, sidebarActions.contains(action) { return false }

    if item.action == #selector(showTranscriptLevel(_:)) {
      (item as? NSMenuItem)?.state = item.tag == state.projectState.transcriptLevel.rawValue ? .on : .off
      return true
    }

    if item.action == #selector(toggleChangedFiles(_:)) {
      (item as? NSMenuItem)?.state = state.projectState.changedFilesOnly ? .on : .off
      return shows(.files) && !state.isFolderless
    }

    if item.action == #selector(showSidebarKind(_:)), SidebarKind.allCases.indices.contains(item.tag) {
      let kind = SidebarKind.allCases[item.tag]
      let menuItem = item as? NSMenuItem

      menuItem?.state = shows(kind) ? .on : .off
      // A list hidden from the picker leaves the View menu too, and so loses its shortcut. Lists in windows have no picker.
      menuItem?.isHidden = (!inWindows && SidebarSettings.shared.hiddenLists.contains(kind.rawValue)) || (kind == .run && state.isFolderless)
      return menuItem?.isHidden != true
    }

    if item.action == #selector(toggleSidebar(_:)), sidebarItem != nil {
      (item as? NSMenuItem)?.title = String(localized: isSidebarShown ? .menuViewHideSidebar : .menuViewShowSidebar)
      return true
    }

    return super.validateUserInterfaceItem(item)
  }
}
