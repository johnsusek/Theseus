import AppKit

/// The conversation with the Viewer's panel at its right, above the bottom panel. The Viewer's width is remembered as its divider is
/// dragged, and a window too narrow for both hides the Viewer and brings it back as it widens.
final class ViewerSplit: NSSplitViewController {
  private static let viewerWidthKey = "ViewerWidth"
  /// The conversation's width the Viewer takes room from before the window grows.
  private static let conversationFloor = 920.0
  /// Holds the conversation on screen.
  let holder = NSView()
  let panel = ViewerPanel()
  private let conversation = NSViewController()
  private let conversationItem: NSSplitViewItem
  private let viewerItem: NSSplitViewItem
  private var hasAppeared = false
  /// How much wider the window got to make room for the Viewer, given back when the Viewer hides.
  private var viewerGrowth = 0.0
  private var viewerWidth: Double { UserDefaults.standard.object(forKey: Self.viewerWidthKey) as? Double ?? 420 }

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
  /// it goes back to the width last dragged.
  override func viewDidAppear() {
    super.viewDidAppear()
    guard !hasAppeared else { return }

    hasAppeared = true
    // The saved frame already holds the room the Viewer took.
    viewerGrowth = 0

    if !viewerItem.isCollapsed { placeDivider() }
  }

  private func placeDivider() { splitView.setPosition(splitView.bounds.width - viewerWidth - splitView.dividerThickness, ofDividerAt: 0) }

  /// Puts `controller`'s view in the panel at the width the Viewer was last dragged to, or closes the panel for nil. The conversation
  /// gives up room down to `conversationFloor`, and the window grows to its right for the rest, as far as its screen allows; closing
  /// gives that growth back.
  func showViewer(_ controller: ViewerViewController?) {
    guard let controller else { return closeViewer() }
    guard controller !== panel.children.first else { return }

    panel.show(controller)
    guard viewerItem.isCollapsed else { return }

    let spare = max(0, holder.frame.width - Self.conversationFloor)

    if let window = view.window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
      var frame = window.frame

      viewerGrowth = max(0, min(viewerWidth - spare, visible.width - frame.width))
      frame.size.width += viewerGrowth
      frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.width))
      window.setFrame(frame, display: true)
    }

    viewerItem.isCollapsed = false
    splitView.layoutSubtreeIfNeeded()
    placeDivider()
  }

  /// Empties the panel even while a narrow window has collapsed it, so widening the window doesn't bring back what was closed.
  private func closeViewer() {
    panel.show(nil)
    guard !viewerItem.isCollapsed else { return }

    viewerItem.isCollapsed = true

    if let window = view.window, viewerGrowth > 0 { window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: window.frame.width - viewerGrowth, height: window.frame.height)), display: true) }

    viewerGrowth = 0
  }

  /// Opening the panel moves the divider too, first to the panel's narrowest, which is not a width anyone chose. Any resize, a collapse
  /// included, shows or hides the toolbar's Viewer section.
  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)

    if panel.toolbar.isShown == viewerItem.isCollapsed { panel.toolbar.isShown = !viewerItem.isCollapsed }

    guard notification.userInfo?["NSSplitViewDividerIndex"] != nil, NSApp.currentEvent?.type == .leftMouseDragged, !viewerItem.isCollapsed else { return }

    UserDefaults.standard.set(panel.view.frame.width, forKey: Self.viewerWidthKey)
  }
}
