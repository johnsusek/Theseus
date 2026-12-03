import AppKit

/// The conversation with the Viewer's panel at its right, above the bottom panel. Each session keeps the width its Viewer's divider was
/// dragged to, and opens at 420 until then. The window grows and shrinks with the Viewer so the conversation keeps its width, and a window too narrow for both hides the
/// Viewer and brings it back as it widens.
final class ViewerSplit: NSSplitViewController {
  /// Holds the conversation on screen.
  let holder = NSView()
  let panel = ViewerPanel()
  private let conversation = NSViewController()
  private let conversationItem: NSSplitViewItem
  private let viewerItem: NSSplitViewItem
  private var hasAppeared = false
  /// The Viewer in the panel, whose session keeps the panel's width.
  private weak var viewer: Viewer?
  private var viewerWidth: Double { SessionPanels.viewerWidth(session: viewer?.conversation.session?.id) ?? 420 }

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
  /// it goes back to the width its session last dragged.
  override func viewDidAppear() {
    super.viewDidAppear()
    guard !hasAppeared else { return }

    hasAppeared = true

    if !viewerItem.isCollapsed { placeDivider() }
  }

  private func placeDivider() { splitView.setPosition(splitView.bounds.width - viewerWidth - splitView.dividerThickness, ofDividerAt: 0) }

  /// Puts the view of `viewer`, while it shows attached, in the panel at the width its session last dragged it to, or closes the panel.
  /// The window grows or shrinks to its right by the change in the panel's width, as far as its screen allows, so the conversation keeps
  /// its width.
  func showViewer(_ viewer: Viewer?) {
    guard let viewer, let controller = viewer.attachedController else { return closeViewer() }
    guard controller !== panel.children.first else { return }

    self.viewer = viewer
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

    viewerItem.isCollapsed = true
    view.window?.widen(by: -width)
  }

  /// Opening the panel moves the divider too, first to the panel's narrowest, which is not a width anyone chose. Any resize, a collapse
  /// included, shows or hides the toolbar's Viewer section.
  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)

    if panel.toolbar.isShown == viewerItem.isCollapsed { panel.toolbar.isShown = !viewerItem.isCollapsed }

    guard notification.userInfo?["NSSplitViewDividerIndex"] != nil, NSApp.currentEvent?.type == .leftMouseDragged, !viewerItem.isCollapsed else { return }

    SessionPanels.setViewerWidth(panel.view.frame.width, session: viewer?.conversation.session?.id)
  }
}
