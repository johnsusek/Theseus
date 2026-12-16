import AppKit

/// The conversation with the Activity panel at its right. The panel opens at `preferredWidth` and keeps its width as the window grows;
/// a window too narrow for both hides it. `ViewerSplit` holds this as its conversation item and does the window math.
final class ActivitySplit: NSSplitViewController {
  static let preferredWidth = 420.0
  let panel = ActivityPanel()
  let panelItem: NSSplitViewItem
  private let conversationItem: NSSplitViewItem

  var isOpen: Bool { !panelItem.isCollapsed }
  /// The panel's width and the divider's, which opening it adds to the window.
  var openWidth: Double { (isOpen ? panel.view.frame.width : Self.preferredWidth) + splitView.dividerThickness }
  var minimumWidth: Double { panelItem.minimumThickness + splitView.dividerThickness }

  init(holder: NSView) {
    let conversation = NSViewController()
    conversation.view = holder
    conversationItem = NSSplitViewItem(viewController: conversation)
    panelItem = NSSplitViewItem(viewController: panel)
    super.init(nibName: nil, bundle: nil)
    conversationItem.canCollapse = false
    conversationItem.minimumThickness = 420
    // A wider window widens the conversation, not the panel.
    panelItem.holdingPriority = .defaultLow + 10
    panelItem.canCollapse = true
    panelItem.canCollapseFromWindowResize = true
    panelItem.minimumThickness = 300
    panelItem.isCollapsed = true
    addSplitViewItem(conversationItem)
    addSplitViewItem(panelItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ActivitySplit is built in code") }

  /// Opens the panel at `width`, or at its preferred width, or closes it. The split view keeps the width an item's view has as it
  /// expands, which the panel's holding priority then defends against divider moves, so the view takes `width` first.
  func setOpen(_ open: Bool, width: Double = preferredWidth) {
    if open { panel.view.setFrameSize(NSSize(width: width, height: panel.view.frame.height)) }

    panelItem.isCollapsed = !open
  }
}
