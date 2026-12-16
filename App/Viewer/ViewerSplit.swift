import AppKit
import TheseusRenderer

/// The conversation with the Viewer's panel at its right, above the bottom panel. The Viewer opens wide enough for a transcript-width
/// column and its margins, and the window grows and shrinks with it so the conversation keeps its width; a window that can't grow
/// enough splits evenly instead, and one too narrow for both hides the Viewer and brings it back as it widens. Resizing the window
/// resizes both panes in proportion, and double-clicking the divider splits them evenly. Stacked, the Viewer sits above the
/// conversation at half the height and the window keeps its size.
final class ViewerSplit: NSSplitViewController {
  /// Holds the conversation on screen.
  let holder = NSView()
  let panel = ViewerPanel()
  let jumpBar = JumpBar()
  private let conversation = NSViewController()
  private let conversationItem: NSSplitViewItem
  private let viewerItem: NSSplitViewItem
  private var hasAppeared = false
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
    conversation.view = holder
    conversationItem = NSSplitViewItem(viewController: conversation)
    viewerItem = NSSplitViewItem(viewController: panel)
    super.init(nibName: nil, bundle: nil)
    conversationItem.canCollapseFromWindowResize = false
    conversationItem.addTopAlignedAccessoryViewController(jumpBar)
    viewerItem.canCollapse = true
    viewerItem.canCollapseFromWindowResize = true
    viewerItem.isCollapsed = true
    addSplitViewItem(conversationItem)
    addSplitViewItem(viewerItem)
    fitThickness()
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

  private func fitThickness() {
    conversationItem.minimumThickness = isStacked ? 200 : 420
    viewerItem.minimumThickness = isStacked ? 160 : 320
  }

  /// Puts the items in the order and direction `isStacked` asks for, keeping the Viewer open or closed. Switching to stacked gives
  /// back the width the Viewer took from the window, and switching back takes it again.
  private func arrange() {
    let isOpen = !viewerItem.isCollapsed
    let frame = view.window?.frame
    let viewerWidth = panel.view.frame.width + splitView.dividerThickness

    removeSplitViewItem(conversationItem)
    removeSplitViewItem(viewerItem)
    splitView.isVertical = !isStacked
    fitThickness()
    addSplitViewItem(isStacked ? viewerItem : conversationItem)
    addSplitViewItem(isStacked ? conversationItem : viewerItem)
    viewerItem.isCollapsed = !isOpen
    guard isOpen else { return }

    if let frame { resize(from: frame, by: isStacked ? -viewerWidth : preferredWidth + splitView.dividerThickness) }

    splitView.layoutSubtreeIfNeeded()

    if isStacked { return placeStacked() }

    place(conversationWidth: splitView.bounds.width - preferredWidth - splitView.dividerThickness)
  }

  /// Splits the height evenly between the Viewer and the conversation.
  private func placeStacked() {
    splitView.setPosition((splitView.bounds.height - splitView.dividerThickness) / 2, ofDividerAt: 0)
  }

  private func placeEvenly() {
    if isStacked { return placeStacked() }

    place(conversationWidth: (splitView.bounds.width - splitView.dividerThickness) / 2)
  }

  /// Moves the divider so the conversation is `conversationWidth` wide, short of squeezing the Viewer under its minimum.
  private func place(conversationWidth: Double) {
    let limit = splitView.bounds.width - splitView.dividerThickness - viewerItem.minimumThickness
    splitView.setPosition(max(conversationItem.minimumThickness, min(conversationWidth, limit)), ofDividerAt: 0)
  }

  /// Puts the view of `viewer`, while it shows attached, in the panel, or closes the panel. A closed panel opens at its preferred width
  /// and the window grows to its right by that much, as far as its screen allows, so the conversation keeps its width.
  func showViewer(_ viewer: Viewer?) {
    guard let viewer, let controller = viewer.attachedController else { return closeViewer() }
    guard controller !== panel.children.first else { return }

    panel.show(controller)
    guard viewerItem.isCollapsed else { return }

    // The frame and width are taken before the panel opens, in case opening it resizes the window too.
    let frame = view.window?.frame
    let width = holder.frame.width

    viewerItem.isCollapsed = false

    if isStacked {
      splitView.layoutSubtreeIfNeeded()
      return placeStacked()
    }

    if let frame { resize(from: frame, by: preferredWidth + splitView.dividerThickness) }

    splitView.layoutSubtreeIfNeeded()

    // A window that could not grow enough, as at the screen's width or in full screen, splits evenly.
    let room = splitView.bounds.width - splitView.dividerThickness - preferredWidth
    if room < width { return placeEvenly() }

    place(conversationWidth: width)
  }

  /// Empties the panel even while a narrow window has collapsed it, so widening the window doesn't bring back what was closed.
  private func closeViewer() {
    panel.show(nil)
    guard !viewerItem.isCollapsed else { return }

    let frame = view.window?.frame
    let width = panel.view.frame.width + splitView.dividerThickness

    viewerItem.isCollapsed = true

    if let frame, !isStacked { resize(from: frame, by: -width) }
  }

  /// Sets the window to `frame` widened by `delta` to its right, or narrowed for a negative one, within its screen's visible frame and
  /// shifted left when it would run off it.
  private func resize(from frame: NSRect, by delta: Double) {
    guard let window = view.window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }

    var target = frame
    target.size.width = min(frame.width + delta, visible.width)
    target.origin.x = max(visible.minX, min(frame.minX, visible.maxX - target.width))
    window.setFrame(target, display: true)
  }

  /// Any resize, a collapse included, shows or hides the Viewer's controls in the toolbar.
  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)

    if panel.toolbar.isShown == viewerItem.isCollapsed { panel.toolbar.isShown = !viewerItem.isCollapsed }
  }

  /// A double-click on the divider splits the panes evenly instead of collapsing the Viewer.
  override func splitView(_ splitView: NSSplitView, shouldCollapseSubview subview: NSView, forDoubleClickOnDividerAt dividerIndex: Int) -> Bool {
    placeEvenly()
    return false
  }
}
