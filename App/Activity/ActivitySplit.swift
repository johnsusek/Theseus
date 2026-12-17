import AppKit

/// The conversation with the Activity panel at its right. `ViewerSplit` holds this as its conversation item.
final class ActivitySplit: NSSplitViewController {
  static let conversationMinimum = 420.0
  let panel = ActivityPanel()
  let panelItem: NSSplitViewItem
  private let conversationItem: NSSplitViewItem

  init(holder: NSView) {
    let conversation = NSViewController()
    conversation.view = holder
    conversationItem = NSSplitViewItem(viewController: conversation)
    panelItem = NSSplitViewItem(inspectorWithViewController: panel)
    super.init(nibName: nil, bundle: nil)
    conversationItem.minimumThickness = Self.conversationMinimum
    panelItem.minimumThickness = 420
    // An inspector item defaults to a fixed 270 points.
    panelItem.maximumThickness = NSSplitViewItem.unspecifiedDimension
    panelItem.canCollapse = true
    panelItem.canCollapseFromWindowResize = true
    panelItem.isCollapsed = true
    addSplitViewItem(conversationItem)
    addSplitViewItem(panelItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ActivitySplit is built in code") }
}
