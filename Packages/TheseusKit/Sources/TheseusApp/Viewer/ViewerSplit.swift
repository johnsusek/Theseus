import AppKit
import TheseusRenderer

/// The conversation column and the Viewer panel at its right, above the bottom panel.
final class ViewerSplit: NSSplitViewController {
  static let conversationMinimum = 420.0
  private static let autosaveName = "ViewerPanel"
  /// Holds the conversation on screen.
  let holder = NSView()
  let panel = ViewerPanel()
  let jumpBar = ConversationJumpBar()
  let historyBar = HistoryBar()
  private let conversationItem: NSSplitViewItem
  private let viewerItem: NSSplitViewItem

  init() {
    let conversation = NSViewController()
    conversation.view = holder
    conversationItem = NSSplitViewItem(viewController: conversation)
    viewerItem = NSSplitViewItem(viewController: panel)
    super.init(nibName: nil, bundle: nil)
    conversationItem.minimumThickness = Self.conversationMinimum
    conversationItem.canCollapseFromWindowResize = false
    // Past the transcript's full column, a wider window goes to the panel. A divider drag can still go further.
    conversationItem.automaticMaximumThickness = TranscriptStyle.columnWidth + TranscriptStyle.columnMargin * 2
    conversationItem.addTopAlignedAccessoryViewController(jumpBar)
    conversationItem.addTopAlignedAccessoryViewController(historyBar)
    viewerItem.addTopAlignedAccessoryViewController(panel.fileBar)
    viewerItem.minimumThickness = 480
    viewerItem.preferredThicknessFraction = 0.4
    viewerItem.canCollapse = true
    // Closing or opening the panel resizes the window, so the conversation keeps its width.
    viewerItem.collapseBehavior = .preferResizingSplitViewWithFixedSiblings
    viewerItem.canCollapseFromWindowResize = true
    viewerItem.isCollapsed = true
    addSplitViewItem(conversationItem)
    addSplitViewItem(viewerItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerSplit is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    splitView.autosaveName = Self.autosaveName
  }

  /// Puts the view of `viewer`, while it shows attached, in the panel, or closes the panel.
  func showViewer(_ viewer: Viewer?) {
    guard let viewer, let controller = viewer.attachedController else { return closeViewer() }
    guard controller !== panel.viewer else { return }

    panel.show(controller)
    viewerItem.isCollapsed = false
  }

  /// The panel is open, not collapsed by a divider drag or a narrow window.
  var isViewerExpanded: Bool { !viewerItem.isCollapsed }

  /// Opens a panel a divider drag or a narrow window collapsed, for an explicit Show.
  func expandViewer() {
    if panel.viewer != nil { viewerItem.isCollapsed = false }
  }

  /// Empties the panel even while a narrow window has collapsed it, so widening the window doesn't bring back what was closed.
  private func closeViewer() {
    panel.show(nil)
    viewerItem.isCollapsed = true
  }

  /// Any resize, a collapse included, shows or hides the Viewer's controls in the toolbar.
  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)

    if panel.toolbar.isShown == viewerItem.isCollapsed { panel.toolbar.isShown = !viewerItem.isCollapsed }
  }
}
