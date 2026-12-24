import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

/// Holds the conversation and the Viewer, and the bottom panel under both, between the sidebars.
final class ConversationSlot: NSSplitViewController {
  let panel: BottomPanel
  /// Runs when the panel hides while it has the keyboard.
  var onPanelFocusLost: () -> Void = {}
  let viewerSplit: ViewerSplit
  private let panelView: PanelView
  private let panelItem: NSSplitViewItem
  /// A swipe under way: the conversation it goes to, in the holder with the one on screen, and the one of the two that slides.
  private var swiping: (other: ConversationView, isBack: Bool, slide: SwipeSlide)?

  init(servers: WindowServers, workspace: Workspace, project: URL) {
    viewerSplit = ViewerSplit()
    panel = BottomPanel(servers: servers, workspace: workspace, project: project)
    panelView = PanelView(panel: panel)
    servers.panel = panel
    let panelController = NSViewController()
    panelController.view = panelView
    panelItem = NSSplitViewItem(viewController: panelController)
    super.init(nibName: nil, bundle: nil)
    let viewerItem = NSSplitViewItem(viewController: viewerSplit)
    viewerItem.canCollapseFromWindowResize = false
    panelItem.minimumThickness = 120
    // Keeps its height as the window resizes, which goes to the conversation.
    panelItem.holdingPriority = .defaultLow + 20
    panelItem.canCollapse = true
    panelItem.canCollapseFromWindowResize = false
    panelItem.isCollapsed = true
    addSplitViewItem(viewerItem)
    addSplitViewItem(panelItem)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationSlot is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    splitView.isVertical = false
    splitView.dividerStyle = .thin
    splitView.autosaveName = "BottomPanel"
    keepCurrent(self) { $0.followPanel() }
  }

  /// Opens or collapses the panel to match its model. It is laid out before it shows its rows, so a new terminal's shell starts at the
  /// size it has on screen.
  private func followPanel() {
    let shows = panel.isShown
    guard shows == panelItem.isCollapsed else { return }

    guard shows else {
      let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: panelView) == true

      panelItem.isCollapsed = true

      if hadFocus { onPanelFocusLost() }

      return
    }

    panelItem.isCollapsed = false
    view.layoutSubtreeIfNeeded()
    panelView.refresh()
  }

  /// Brings the panel in line with its model now, where a command would otherwise wait a turn, and gives a selected terminal the keyboard.
  func focusPanel() {
    followPanel()
    panelView.focusOutput()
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
