import AppKit
import ClaudeWorkspace
import TheseusCore

/// A project window's content: the sidebar of sessions, files and the other lists, and a slot that holds the conversation on screen
/// and the Viewer over the bottom panel. The quick conversation has no sidebar. While the sidebar window is in use, the sidebar
/// column stays empty and collapsed, and the sidebar shows there while it follows this window.
final class ProjectSplitController: NSSplitViewController {
  private static let autosaveName = "ProjectPanels"
  let state: ProjectWindowState
  var container: SidebarContainer? { state.container }
  let slot: ConversationSlot
  private let sidebarSlot: SidebarSlot?
  private let sidebarItem: NSSplitViewItem?
  /// The app's sidebar window, for project windows.
  private weak var sidebarWindow: SidebarWindow?
  /// The sidebars show in the sidebar window.
  private var inWindow: Bool { sidebarWindow?.isEnabled == true }
  /// The sidebar shows, in its column or in the sidebar window.
  var isSidebarShown: Bool {
    guard let sidebarWindow, inWindow else { return sidebarItem?.isCollapsed == false }

    return sidebarItem != nil && sidebarWindow.isShown && sidebarWindow.followed?.split === self
  }
  /// The sidebar column is open, or was when the sidebar moved to the sidebar window, which it opens to again when it comes back.
  var showsSidebarPanel: Bool
  /// The sidebar and the conversation at their minimums, which is all that's left once the right panel collapses.
  var minimumWidth: Double { ((inWindow ? nil : sidebarItem).map { max(0, $0.minimumThickness) + splitView.dividerThickness } ?? 0) + ViewerSplit.conversationMinimum }
  private var collapseObservation: NSKeyValueObservation?
  /// Runs when the sidebar shows or hides, by a command or a divider drag.
  var onSidebarShownChange: () -> Void = {}

  init(state: ProjectWindowState, servers: WindowServers, workspace: Workspace, showsSidebar: Bool, sidebarWindow: SidebarWindow?) {
    self.state = state
    showsSidebarPanel = showsSidebar
    self.sidebarWindow = sidebarWindow
    slot = ConversationSlot(servers: servers, workspace: workspace, project: state.project)
    sidebarSlot = state.container.map { _ in SidebarSlot() }
    sidebarItem = sidebarSlot.map { NSSplitViewItem(sidebarWithViewController: $0) }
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
    sidebarItem.isCollapsed = inWindow || !showsSidebarPanel

    if !inWindow { sidebarSlot?.show(container) }

    // Covers View > Show Sidebar, the toolbar button and dragging the divider closed or open.
    collapseObservation = sidebarItem.observe(\.isCollapsed) { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self, let shows = self.sidebarItem.map({ !$0.isCollapsed }) else { return }

        if !self.inWindow {
          self.showsSidebarPanel = shows
          self.container?.setShown(shows)
        }

        self.onSidebarShownChange()
      }
    }
  }

  /// Puts the sidebar in its column as it was left, or, while the sidebar window is in use, leaves the column empty and collapsed and
  /// shows the sidebar's list only while the sidebar window holds it.
  func placeSidebar() {
    guard let sidebarItem, let sidebarSlot, let container else { return }

    if inWindow {
      sidebarItem.isCollapsed = true
      sidebarSlot.show(nil)
      container.setShown(isSidebarShown)
    } else {
      sidebarSlot.show(container)
      sidebarItem.isCollapsed = !showsSidebarPanel
      container.setShown(showsSidebarPanel)
    }

    view.window?.contentMinSize.width = minimumWidth
  }

  /// The empty column's divider takes no drags while the sidebar window is in use, so it can't be dragged open.
  override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
    guard !inWindow else { return .zero }

    return super.splitView(splitView, effectiveRect: proposedEffectiveRect, forDrawnRect: drawnRect, ofDividerAt: dividerIndex)
  }

  /// View > Show Sidebar and the toolbar's sidebar button.
  override func toggleSidebar(_ sender: Any?) {
    if let sidebarWindow, inWindow {
      // Only the followed window hides the sidebar window; show_pane for another window's conversation opens it.
      guard sidebarWindow.followed?.split === self else { return sidebarWindow.reveal(takesKeyboard: false) }

      return sidebarWindow.toggleSidebar(sender)
    }

    guard let sidebarItem else { return }

    let shows = sidebarItem.isCollapsed
    sidebarItem.animator().isCollapsed = !shows
    // Before the animation ends, so a list shown by name can take the keyboard at once.
    container?.setShown(shows)
  }

  func shows(_ kind: SidebarKind) -> Bool { isSidebarShown && container?.kinds.contains(kind) == true }

  /// Takes `kind`'s list off the sidebar's stack, or closes the sidebar when it is the only list there.
  func hideSidebar(_ kind: SidebarKind) {
    guard let container, shows(kind) else { return }

    guard container.kinds.count > 1 else { return toggleSidebar(nil) }

    container.hide(kind)
  }

  /// Shows `kind`'s list, opening the sidebar first when it is closed. The sidebar window comes in front, and takes the keyboard when
  /// `takesKeyboard`.
  func showSidebar(_ kind: SidebarKind, takesKeyboard: Bool = true) {
    guard let container else { return }

    if let sidebarWindow, inWindow {
      sidebarWindow.reveal(takesKeyboard: takesKeyboard)
      return container.show(kind)
    }

    let opensSidebar = !isSidebarShown
    container.show(kind)

    if opensSidebar {
      toggleSidebar(nil)
      container.focus()
    }
  }

  /// View > Sessions, Files and the other lists: adds the list to the sidebar's stack and moves the keyboard to it, or takes it off
  /// the stack when it has the keyboard already.
  @objc func showSidebarKind(_ sender: NSMenuItem) {
    guard SidebarKind.allCases.indices.contains(sender.tag) else { return }

    let kind = SidebarKind.allCases[sender.tag]
    guard let container, shows(kind), container.holdsKeyboard(kind), container.kinds.count > 1 else { return showSidebar(kind) }

    container.hide(kind)
  }

  /// View > Transcript, for every conversation in the project without a level of its own from the prompt row.
  @objc func showTranscriptLevel(_ sender: NSMenuItem) {
    guard let level = TranscriptLevel(rawValue: sender.tag) else { return }

    state.projectState.transcriptLevel = level
  }

  /// Narrows the files sidebar to the files git has changes to, or shows every file again.
  @objc func toggleChangedFiles(_ sender: Any?) {
    guard container != nil else { return }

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
      return shows(.files)
    }

    if item.action == #selector(showSidebarKind(_:)), SidebarKind.allCases.indices.contains(item.tag) {
      let kind = SidebarKind.allCases[item.tag]
      let menuItem = item as? NSMenuItem

      menuItem?.state = shows(kind) ? .on : .off
      // A list hidden from the picker leaves the View menu too, and so loses its shortcut.
      menuItem?.isHidden = SidebarSettings.shared.hiddenLists.contains(kind.rawValue)
      return menuItem?.isHidden != true
    }

    if item.action == #selector(toggleSidebar(_:)), sidebarItem != nil {
      (item as? NSMenuItem)?.title = String(localized: isSidebarShown ? .menuViewHideSidebar : .menuViewShowSidebar)
      return true
    }

    return super.validateUserInterfaceItem(item)
  }
}
