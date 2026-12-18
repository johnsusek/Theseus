import AppKit
import TheseusRenderer

/// The conversation with the right panel at its right, above the bottom panel, or above the conversation when stacked. The panel
/// shows the Viewer or the Activity list.
final class ViewerSplit: NSSplitViewController {
  static let conversationMinimum = 420.0
  /// Holds the conversation on screen.
  let holder = NSView()
  let panel = ViewerPanel()
  let jumpBar = JumpBar()
  let historyBar = HistoryBar()
  private let conversationItem: NSSplitViewItem
  private let viewerItem: NSSplitViewItem
  private var hasAppeared = false
  private var reportedActivity = false
  /// Runs when the Activity list comes on screen or leaves it.
  var onActivityVisibilityChanged: (Bool) -> Void = { _ in }
  /// The panel is open on the Activity list.
  var isActivityShown: Bool { !viewerItem.isCollapsed && panel.showsActivity && panel.viewer != nil }
  /// The width the Viewer opens at: a transcript-width column and its margins.
  private let preferredWidth = TranscriptStyle.columnWidth + 2 * TranscriptStyle.columnMargin
  /// The Viewer above the conversation instead of at its right.
  var isStacked = false {
    didSet {
      guard isStacked != oldValue else { return }

      panel.toolbar.isStacked = isStacked
      arrange()
    }
  }

  init() {
    let conversation = NSViewController()
    conversation.view = holder
    conversationItem = NSSplitViewItem(viewController: conversation)
    viewerItem = NSSplitViewItem(viewController: panel)
    super.init(nibName: nil, bundle: nil)
    conversationItem.minimumThickness = Self.conversationMinimum
    conversationItem.canCollapseFromWindowResize = false
    conversationItem.addTopAlignedAccessoryViewController(jumpBar)
    conversationItem.addTopAlignedAccessoryViewController(historyBar)
    viewerItem.minimumThickness = 320
    // Keeps its width as the window resizes, which goes to the conversation.
    viewerItem.holdingPriority = .defaultLow + 20
    viewerItem.canCollapse = true
    viewerItem.canCollapseFromWindowResize = true
    viewerItem.isCollapsed = true
    addSplitViewItem(conversationItem)
    addSplitViewItem(viewerItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerSplit is built in code") }

  /// A window that opens with the Viewer shown takes its saved frame after the panel opened; the Viewer goes back to its preferred width
  /// and the conversation takes the rest.
  override func viewDidAppear() {
    super.viewDidAppear()
    guard !hasAppeared else { return }

    hasAppeared = true

    guard !viewerItem.isCollapsed else { return }

    if isStacked { return placeStacked() }

    place(conversationWidth: splitView.bounds.width - preferredWidth - splitView.dividerThickness)
  }

  /// Puts the items in the order and direction `isStacked` asks for, keeping the Viewer open or closed.
  private func arrange() {
    let isOpen = !viewerItem.isCollapsed

    removeSplitViewItem(conversationItem)
    removeSplitViewItem(viewerItem)
    splitView.isVertical = !isStacked
    addSplitViewItem(isStacked ? viewerItem : conversationItem)
    addSplitViewItem(isStacked ? conversationItem : viewerItem)
    viewerItem.isCollapsed = !isOpen
  }

  /// Moves the divider to where `other`'s is when both show the Viewer the same way. A window that has not appeared yet keeps it there
  /// rather than going back to the preferred width when it does.
  func matchDivider(of other: ViewerSplit) {
    guard !viewerItem.isCollapsed, !other.viewerItem.isCollapsed, isStacked == other.isStacked else { return }

    hasAppeared = true

    let first = other.splitView.arrangedSubviews[0].frame
    splitView.layoutSubtreeIfNeeded()
    splitView.setPosition(isStacked ? first.height : first.width, ofDividerAt: 0)
  }

  /// Splits the height evenly between the Viewer and the conversation.
  private func placeStacked() {
    splitView.setPosition((splitView.bounds.height - splitView.dividerThickness) / 2, ofDividerAt: 0)
  }

  /// Moves the divider so the conversation is `conversationWidth` wide, short of squeezing the Viewer under its minimum.
  private func place(conversationWidth: Double) {
    let limit = splitView.bounds.width - splitView.dividerThickness - viewerItem.minimumThickness
    splitView.setPosition(max(conversationItem.minimumThickness, min(conversationWidth, limit)), ofDividerAt: 0)
  }

  /// Puts the view of `viewer`, while it shows attached, in the panel, or closes the panel.
  func showViewer(_ viewer: Viewer?) {
    guard let viewer, let controller = viewer.attachedController else { return closeViewer() }
    guard controller !== panel.viewer else { return }

    panel.show(controller)
    viewerItem.isCollapsed = false
    reportActivity()
  }

  /// The panel is open, not collapsed by a divider drag or a narrow window.
  var isViewerExpanded: Bool { !viewerItem.isCollapsed }

  /// Opens a panel a divider drag or a narrow window collapsed, for an explicit Show.
  func expandViewer() {
    if panel.viewer != nil { viewerItem.isCollapsed = false }
  }

  /// Turns the panel to the Activity list or back to the Viewer.
  func setShowsActivity(_ shows: Bool) {
    panel.showsActivity = shows
    reportActivity()
  }

  /// Empties the panel even while a narrow window has collapsed it, so widening the window doesn't bring back what was closed.
  private func closeViewer() {
    panel.show(nil)
    viewerItem.isCollapsed = true
    reportActivity()
  }

  /// Any resize, a collapse included, shows or hides the Viewer's controls in the toolbar.
  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)

    if panel.toolbar.isShown == viewerItem.isCollapsed { panel.toolbar.isShown = !viewerItem.isCollapsed }

    reportActivity()
  }

  private func reportActivity() {
    let shown = isActivityShown
    guard reportedActivity != shown else { return }

    reportedActivity = shown
    onActivityVisibilityChanged(shown)
  }
}
