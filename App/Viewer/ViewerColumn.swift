import AppKit

/// The Viewer's panel, a column of the project window's split view between the conversation and the files sidebar. Its width is
/// remembered as its divider is dragged.
@MainActor
final class ViewerColumn {
  private static let widthKey = "ViewerWidth"
  /// The conversation's width the Viewer takes room from before the window grows.
  private static let conversationFloor = 920.0
  /// The divider at the Viewer's leading edge, after the sidebar's.
  static let dividerIndex = 1
  let panel = ViewerPanel()
  let item: NSSplitViewItem
  weak var splitView: NSSplitView?
  private unowned let conversation: NSViewController
  private var hasAppeared = false
  /// How much wider the window got to make room for the Viewer, given back when the Viewer hides.
  private var growth = 0.0
  private var width: Double { UserDefaults.standard.object(forKey: Self.widthKey) as? Double ?? 420 }

  init(beside conversation: NSViewController) {
    self.conversation = conversation
    item = NSSplitViewItem(viewController: panel)
    item.minimumThickness = 320
    item.canCollapse = true
    item.isCollapsed = true
  }

  /// A window that opens with the Viewer shown takes its saved frame after the panel opened, and the panel takes up the difference;
  /// it goes back to the width last dragged.
  func appear() {
    guard !hasAppeared else { return }

    hasAppeared = true
    // The saved frame already holds the room the Viewer took.
    growth = 0

    if !item.isCollapsed { placeDivider() }
  }

  private func placeDivider() {
    guard let splitView else { return }

    splitView.setPosition(panel.view.frame.maxX - width - splitView.dividerThickness, ofDividerAt: Self.dividerIndex)
  }

  /// Puts `controller`'s view in the panel at the width the Viewer was last dragged to, or closes the panel for nil. The conversation
  /// gives up room down to `conversationFloor`, and the window grows to its right for the rest, as far as its screen allows; closing
  /// gives that growth back.
  func show(_ controller: NSViewController?) {
    guard let controller else { return close() }
    guard controller !== panel.children.first else { return }

    panel.show(controller)
    guard item.isCollapsed else { return }

    let spare = max(0, conversation.view.frame.width - Self.conversationFloor)

    if let window = splitView?.window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
      var frame = window.frame

      growth = max(0, min(width - spare, visible.width - frame.width))
      frame.size.width += growth
      frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - frame.width))
      window.setFrame(frame, display: true)
    }

    item.isCollapsed = false
    splitView?.layoutSubtreeIfNeeded()
    placeDivider()
  }

  /// Empties the panel even while a narrow window has collapsed it, so widening the window doesn't bring back what was closed.
  private func close() {
    panel.show(nil)
    guard !item.isCollapsed else { return }

    item.isCollapsed = true

    if let window = splitView?.window, growth > 0 { window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: window.frame.width - growth, height: window.frame.height)), display: true) }

    growth = 0
  }

  /// Opening the panel moves the divider too, first to the panel's narrowest, which is not a width anyone chose.
  func dividerMoved(_ notification: Notification) {
    guard notification.userInfo?["NSSplitViewDividerIndex"] as? Int == Self.dividerIndex, NSApp.currentEvent?.type == .leftMouseDragged, !item.isCollapsed else { return }

    UserDefaults.standard.set(panel.view.frame.width, forKey: Self.widthKey)
  }
}
