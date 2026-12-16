import AppKit
import TheseusCore

/// Holds the conversation and the Viewer, and the bottom panel under both, between the sidebars.
final class ConversationSlot: NSViewController, NSSplitViewDelegate {
  private static let panelHeightKey = "BottomPanelHeight"
  let panel: BottomPanel
  /// Runs when the panel hides while it has the keyboard.
  var onPanelFocusLost: () -> Void = {}
  private let split = NSSplitView()
  let viewerSplit: ViewerSplit
  private let panelView: PanelView
  /// A swipe under way: the conversation it goes to, in the holder with the one on screen, and the one of the two that slides.
  private var swiping: (other: ConversationView, isBack: Bool, slide: SwipeSlide)?

  init(servers: WindowServers) {
    viewerSplit = ViewerSplit()
    panel = BottomPanel(servers: servers)
    panelView = PanelView(panel: panel)
    servers.panel = panel
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationSlot is built in code") }

  override func loadView() {
    split.isVertical = false
    split.dividerStyle = .thin
    split.delegate = self
    addChild(viewerSplit)
    split.addArrangedSubview(viewerSplit.view)
    // The conversation and Viewer take the window's growth and the panel keeps its height.
    split.setHoldingPriority(.defaultLow - 1, forSubviewAt: 0)
    panelView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
    view = split
    keepCurrent(self) { $0.followPanel() }
  }

  /// The panel is in the split view only while it shows, at the height it was last dragged to: a split view keeps the divider of a
  /// hidden pane on screen. It is laid out before it shows its rows, so a new terminal's shell starts at the size it has on screen.
  private func followPanel() {
    let shows = panel.isShown
    guard shows != (panelView.superview != nil) else { return }

    guard shows else {
      let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: panelView) == true

      panelView.removeFromSuperview()

      if hadFocus { onPanelFocusLost() }

      return
    }

    split.addArrangedSubview(panelView)
    let height = UserDefaults.standard.object(forKey: Self.panelHeightKey) as? Double ?? 210
    split.setPosition(split.bounds.height - height - split.dividerThickness, ofDividerAt: 0)
    split.layoutSubtreeIfNeeded()
    panelView.refresh()
  }

  /// Brings the panel in line with its model now, where a command would otherwise wait a turn, and gives a selected terminal the keyboard.
  func focusPanel() {
    followPanel()
    panelView.focusOutput()
  }

  /// Only a drag of the divider carries its index.
  func splitViewDidResizeSubviews(_ notification: Notification) {
    guard notification.userInfo?["NSSplitViewDividerIndex"] != nil, panelView.superview != nil else { return }

    UserDefaults.standard.set(panelView.frame.height, forKey: Self.panelHeightKey)
  }

  func show(_ content: NSView) {
    let holder = viewerSplit.holder

    endSwipe(keepsPicture: false)
    guard content.superview !== holder else { return }

    _ = view
    holder.subviews.forEach { $0.removeFromSuperview() }
    fill(with: content, .above, nil)
  }

  private func fill(with content: NSView, _ place: NSWindow.OrderingMode, _ sibling: NSView?) {
    let holder = viewerSplit.holder

    content.translatesAutoresizingMaskIntoConstraints = false
    content.frame = holder.bounds
    holder.addSubview(content, positioned: place, relativeTo: sibling)
    NSLayoutConstraint.activate([
      content.topAnchor.constraint(equalTo: holder.topAnchor),
      content.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: holder.trailingAnchor)
    ])
  }

  /// Starts a swipe to `other`, unless it is the one under way. Back puts `other` under the conversation on screen, which slides off
  /// it; Forward puts it on top, to slide in. `other` shows its picture, since its transcript is released while it is off screen.
  func beginSwipe(to other: ConversationView, isBack: Bool) {
    let holder = viewerSplit.holder
    guard swiping?.other !== other || swiping?.isBack != isBack else { return }

    endSwipe(keepsPicture: false)
    guard let shown = holder.subviews.first, shown !== other else { return }

    other.showPicture()
    fill(with: other, isBack ? .below : .above, shown)
    holder.layoutSubtreeIfNeeded()
    holder.clipsToBounds = true
    swiping = (other, isBack, SwipeSlide(isBack ? shown : other))
  }

  /// Follows the swipe to `amount` of the way: 1 is all the way Back and -1 all the way Forward.
  func swipe(_ amount: CGFloat) {
    guard let swiping else { return }

    let offset = swiping.isBack ? amount : 1 + amount
    swiping.slide.move(by: offset * viewerSplit.holder.bounds.width)
  }

  /// Takes the swipe's other conversation back out. Its picture stays up when the swipe went through, until its transcript is back.
  func endSwipe(keepsPicture: Bool) {
    guard let swiping else { return }

    self.swiping = nil
    swiping.slide.end()
    swiping.other.removeFromSuperview()
    viewerSplit.holder.clipsToBounds = false

    if !keepsPicture { swiping.other.hidePicture() }
  }
}
