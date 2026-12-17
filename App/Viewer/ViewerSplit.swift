import AppKit
import TheseusRenderer

/// The conversation with the Viewer's panel at its right, above the bottom panel. The Viewer opens wide enough for a transcript-width
/// column and its margins, and the window grows and shrinks with it so the conversation keeps its width; a window too narrow for both
/// hides the Viewer and brings it back as it widens. Narrowing the window takes from a conversation wider than its transcript's column,
/// then from the Activity panel down to its minimum, then by hiding the panel, before the Viewer. Stacked, the Viewer sits above the conversation at half the height and the window keeps its size. The
/// conversation's item holds the conversation and the Activity panel, which counts as part of the conversation in all of this.
final class ViewerSplit: NSSplitViewController {
  /// Holds the conversation on screen.
  let holder = NSView()
  let panel = ViewerPanel()
  let jumpBar = JumpBar()
  /// The conversation and the Activity panel, as the conversation's item.
  let activity: ActivitySplit
  private let conversationItem: NSSplitViewItem
  private let viewerItem: NSSplitViewItem
  private var hasAppeared = false
  /// The width the Viewer opens at: a transcript-width column and its margins.
  private let preferredWidth = TranscriptStyle.columnWidth + 2 * TranscriptStyle.columnMargin
  /// Set while this class moves the divider, so its own move during a live resize doesn't count as the window narrowing.
  private var isPlacing = false
  /// The Viewer's width after the last resize, which a narrowing window gives back while the conversation has room to spare.
  private var lastViewerWidth = 0.0
  /// Set while a narrowing window has hidden the Activity panel to keep the Viewer's width: the window width that brings the panel back
  /// and the Viewer's width then.
  private var activityHidden: (windowWidth: Double, viewerWidth: Double)?
  /// The Viewer above the conversation instead of at its right.
  var isStacked = false {
    didSet {
      guard isStacked != oldValue else { return }

      panel.toolbar.isStacked = isStacked
      arrange()
    }
  }

  init() {
    activity = ActivitySplit(holder: holder)
    conversationItem = NSSplitViewItem(viewController: activity)
    viewerItem = NSSplitViewItem(viewController: panel)
    super.init(nibName: nil, bundle: nil)
    // A wider window widens the Viewer before the conversation.
    conversationItem.holdingPriority = .defaultLow + 5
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

  /// Beside an open Viewer, the conversation's item keeps room for the Activity panel too, so a narrowing window hides the Viewer
  /// first; once the Viewer is hidden, the panel can go next. `viewerOpen` true counts a Viewer about to open.
  private func fitThickness(viewerOpen: Bool? = nil) {
    let keepsActivity = !isStacked && activity.isOpen && (viewerOpen ?? !viewerItem.isCollapsed)
    let conversation = (isStacked ? 200 : 420) + (keepsActivity ? activity.minimumWidth : 0)
    let viewer = isStacked ? 160.0 : 320

    if conversationItem.minimumThickness != conversation { conversationItem.minimumThickness = conversation }

    if viewerItem.minimumThickness != viewer { viewerItem.minimumThickness = viewer }
  }

  /// The Activity panel's width and its divider's while it is open.
  private var activityWidth: Double { activity.isOpen ? activity.openWidth : 0 }

  /// Opens or closes the Activity panel. Opening widens the window to its right by the panel's width, as far as its screen allows, and
  /// takes what it could not from the Viewer down to its minimum, then from the conversation; closing gives that width back.
  /// `resizing` false keeps the window's frame, for a window that takes a saved or matched frame next.
  func showActivity(_ shown: Bool, resizing: Bool = true) {
    activityHidden = nil
    guard activity.isOpen != shown else { return }

    let frame = view.window?.frame
    let width = activity.view.frame.width
    let delta = activity.openWidth
    let besideViewer = !isStacked && !viewerItem.isCollapsed

    if !shown {
      activity.setOpen(false)
      fitThickness()
    }

    if resizing, let frame { resize(from: frame, by: shown ? delta : -delta) }

    splitView.layoutSubtreeIfNeeded()

    if resizing, besideViewer { place(conversationWidth: shown ? width + delta : width - delta) }

    guard shown else { return }

    activity.setOpen(true)
    fitThickness()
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

  /// Moves the divider to where `other`'s is when both show the Viewer the same way. A window that has not appeared yet keeps it there
  /// rather than going back to the preferred width when it does.
  func matchDivider(of other: ViewerSplit) {
    // An open panel takes a new width only as it expands.
    if other.activity.isOpen {
      activity.setOpen(false)
      activity.setOpen(true, width: other.activity.panel.view.frame.width)
    }

    fitThickness()

    guard !viewerItem.isCollapsed, !other.viewerItem.isCollapsed, isStacked == other.isStacked else { return }

    hasAppeared = true
    isPlacing = true
    defer { isPlacing = false }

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
    isPlacing = true
    defer { isPlacing = false }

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

    // Room for the Activity panel first, so the opening Viewer doesn't squeeze it shut.
    fitThickness(viewerOpen: true)
    viewerItem.isCollapsed = false

    if isStacked {
      splitView.layoutSubtreeIfNeeded()
      return placeStacked()
    }

    if let frame { resize(from: frame, by: preferredWidth + splitView.dividerThickness) }

    splitView.layoutSubtreeIfNeeded()

    // A window that could not grow enough, as at the screen's width or in full screen, takes the rest from a conversation wider than
    // its transcript's column.
    let room = splitView.bounds.width - splitView.dividerThickness - preferredWidth
    place(conversationWidth: max(min(width + activityWidth, room), min(width, preferredWidth) + activityWidth))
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

    fitThickness()

    let live = !isPlacing && !isStacked && view.window?.inLiveResize == true

    if live, let hidden = activityHidden, splitView.bounds.width >= hidden.windowWidth { reopenActivity(viewerWidth: hidden.viewerWidth) }

    if live, !viewerItem.isCollapsed { keepViewerWhileNarrowing() }

    lastViewerWidth = panel.view.frame.width
  }

  /// The window's resize squeezes the Viewer first; the divider moves left to hand back the width it lost, taken from a conversation
  /// wider than the transcript's column and its margins, then from an open Activity panel down to its minimum, then by hiding the panel.
  private func keepViewerWhileNarrowing() {
    let width = panel.view.frame.width
    let lost = lastViewerWidth - width
    let holderSpare = max(0, holder.frame.width - preferredWidth)
    let activitySpare = activity.isOpen ? max(0, activity.panel.view.frame.width - activity.panelItem.minimumThickness) : 0
    guard lost > 0 else { return }

    isPlacing = true
    defer { isPlacing = false }

    if activity.isOpen, lost > holderSpare + activitySpare {
      activityHidden = (splitView.bounds.width + lost, lastViewerWidth)
      activity.setOpen(false)
      fitThickness()
      splitView.layoutSubtreeIfNeeded()
      splitView.setPosition(splitView.bounds.width - lastViewerWidth - splitView.dividerThickness, ofDividerAt: 0)
      return
    }

    guard holderSpare + activitySpare > 0 else { return }

    let fromHolder = min(lost, holderSpare)
    let fromActivity = min(lost - fromHolder, activitySpare)
    let holderWidth = holder.frame.width - fromHolder
    splitView.setPosition(splitView.bounds.width - width - fromHolder - fromActivity - splitView.dividerThickness, ofDividerAt: 0)
    guard fromActivity > 0 else { return }

    // The inner split shrinks the conversation before the panel, so its divider moves to take the rest from the panel.
    activity.view.layoutSubtreeIfNeeded()
    activity.splitView.setPosition(holderWidth, ofDividerAt: 0)
  }

  /// Brings back the Activity panel a narrowing window hid, at its minimum width, with the Viewer back at `viewerWidth`.
  private func reopenActivity(viewerWidth: Double) {
    activityHidden = nil
    isPlacing = true
    defer { isPlacing = false }

    activity.setOpen(true, width: activity.panelItem.minimumThickness)
    fitThickness()
    splitView.layoutSubtreeIfNeeded()
    guard !viewerItem.isCollapsed else { return }

    place(conversationWidth: splitView.bounds.width - viewerWidth - splitView.dividerThickness)
  }
}
