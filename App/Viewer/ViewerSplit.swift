import AppKit

/// The conversation with the Viewer's panel at its right, above the bottom panel. The window keeps the width its Viewer's divider was
/// dragged to, which a relaunch brings back with the window, and opens at 720 until then. The window grows and shrinks with the Viewer so the conversation keeps its width, and a window too narrow for both hides the
/// Viewer and brings it back as it widens.
final class ViewerSplit: NSSplitViewController {
  /// Holds the conversation on screen.
  let holder = NSView()
  let panel = ViewerPanel()
  private let conversation = NSViewController()
  private let conversationItem: NSSplitViewItem
  private let viewerItem: NSSplitViewItem
  private var hasAppeared = false
  /// The width the Viewer's divider was last dragged to in this window.
  var viewerWidth = 720.0
  /// Set while this class moves the divider or collapses the panel, so only a drag sets `viewerWidth`.
  private var isPlacing = false

  init() {
    conversation.view = holder
    conversationItem = NSSplitViewItem(viewController: conversation)
    viewerItem = NSSplitViewItem(viewController: panel)
    super.init(nibName: nil, bundle: nil)
    // A wider window widens the Viewer before the conversation.
    conversationItem.holdingPriority = .defaultLow + 5
    conversationItem.minimumThickness = 420
    conversationItem.canCollapseFromWindowResize = false
    viewerItem.minimumThickness = 320
    viewerItem.canCollapse = true
    viewerItem.canCollapseFromWindowResize = true
    viewerItem.isCollapsed = true
    addSplitViewItem(conversationItem)
    addSplitViewItem(viewerItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerSplit is built in code") }

  /// A window that opens with the Viewer shown takes its saved frame after the panel opened, and the panel takes up the difference;
  /// it goes back to the width last dragged in this window.
  override func viewDidAppear() {
    super.viewDidAppear()
    guard !hasAppeared else { return }

    hasAppeared = true
    isPlacing = true
    defer { isPlacing = false }

    if !viewerItem.isCollapsed { placeDivider() }
  }

  private func placeDivider() { splitView.setPosition(splitView.bounds.width - viewerWidth - splitView.dividerThickness, ofDividerAt: 0) }

  /// Puts the view of `viewer`, while it shows attached, in the panel at the width last dragged in this window, or closes the panel.
  /// The window grows or shrinks to its right by the change in the panel's width, as far as its screen allows, so the conversation keeps
  /// its width.
  func showViewer(_ viewer: Viewer?) {
    guard let viewer, let controller = viewer.attachedController else { return closeViewer() }
    guard controller !== panel.children.first else { return }

    isPlacing = true
    defer { isPlacing = false }
    panel.show(controller)
    guard viewerItem.isCollapsed else {
      view.window?.widen(by: viewerWidth - panel.view.frame.width)
      splitView.layoutSubtreeIfNeeded()
      return placeDivider()
    }

    view.window?.widen(by: viewerWidth + splitView.dividerThickness)
    viewerItem.isCollapsed = false
    splitView.layoutSubtreeIfNeeded()
    placeDivider()
  }

  /// Empties the panel even while a narrow window has collapsed it, so widening the window doesn't bring back what was closed.
  private func closeViewer() {
    panel.show(nil)
    guard !viewerItem.isCollapsed else { return }

    let width = panel.view.frame.width + splitView.dividerThickness

    isPlacing = true
    defer { isPlacing = false }
    viewerItem.isCollapsed = true
    view.window?.widen(by: -width)
  }

  /// Any resize, a collapse included, shows or hides the Viewer's controls in the toolbar. Only a mouse drag of the divider sets
  /// `viewerWidth`: opening the panel first lays it out at its narrowest in a later layout pass, after `isPlacing` is cleared, and resizing
  /// the window squeezes it, and neither is a width anyone chose.
  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)

    if panel.toolbar.isShown == viewerItem.isCollapsed { panel.toolbar.isShown = !viewerItem.isCollapsed }

    guard notification.userInfo?["NSSplitViewDividerIndex"] != nil, !isPlacing, !viewerItem.isCollapsed, NSApp.currentEvent?.type == .leftMouseDragged, view.window?.inLiveResize == false else { return }

    viewerWidth = panel.view.frame.width
  }
}
