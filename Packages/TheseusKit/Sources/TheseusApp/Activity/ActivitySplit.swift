import AppKit

/// The conversation column: the Activity list above the conversation, collapsed while it is closed.
final class ActivitySplit: NSSplitViewController {
  let activity = ActivityPanel()
  private let activityItem: NSSplitViewItem
  private var reported = false
  /// Runs when the Activity list comes on screen or leaves it, a divider drag included.
  var onShownChange: (Bool) -> Void = { _ in }
  var isShown: Bool { !activityItem.isCollapsed }

  init(conversation: NSView) {
    let holder = NSViewController()
    holder.view = conversation
    activityItem = NSSplitViewItem(viewController: activity)
    super.init(nibName: nil, bundle: nil)
    activityItem.minimumThickness = 120
    activityItem.preferredThicknessFraction = 0.35
    // Keeps its height as the window resizes, which goes to the conversation.
    activityItem.holdingPriority = .defaultLow + 20
    activityItem.canCollapse = true
    activityItem.canCollapseFromWindowResize = false
    activityItem.isCollapsed = true
    let conversationItem = NSSplitViewItem(viewController: holder)
    conversationItem.minimumThickness = 200
    addSplitViewItem(activityItem)
    addSplitViewItem(conversationItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ActivitySplit is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    splitView.isVertical = false
    splitView.dividerStyle = .thin
    splitView.autosaveName = "ActivitySplit"
  }

  func setShown(_ shown: Bool) {
    guard shown == activityItem.isCollapsed else { return }

    activityItem.isCollapsed = !shown
    report()
  }

  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)
    report()
  }

  private func report() {
    guard reported != isShown else { return }

    reported = isShown
    onShownChange(isShown)
  }
}
