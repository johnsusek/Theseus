import AppKit
import MacTabs

/// Holds the conversation and the Viewer, and the bottom panel under both, between the sidebars.
final class ConversationSlot: NSViewController, NSSplitViewDelegate {
  private static let panelHeightKey = "BottomPanelHeight"
  let panel: BottomPanel
  /// Runs when the panel hides while it has the keyboard.
  var onPanelFocusLost: () -> Void = {}
  private let split = NSSplitView()
  let viewerSplit = ViewerSplit()
  let tabs = TabStrip()
  private let contentHolder = NSView()
  private let panelView: PanelView

  init(servers: WindowServers, runner: PreviewServers) {
    panel = BottomPanel(servers: servers, runner: runner)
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

    let holder = viewerSplit.holder

    for child in [tabs, contentHolder] {
      child.translatesAutoresizingMaskIntoConstraints = false
      holder.addSubview(child)
    }

    NSLayoutConstraint.activate([
      tabs.topAnchor.constraint(equalTo: holder.topAnchor),
      tabs.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      tabs.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
      contentHolder.topAnchor.constraint(equalTo: tabs.bottomAnchor),
      contentHolder.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      contentHolder.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
      contentHolder.bottomAnchor.constraint(equalTo: holder.bottomAnchor)
    ])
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
    _ = view
    let holder = contentHolder
    guard content.superview !== holder else { return }
    holder.subviews.forEach { $0.removeFromSuperview() }
    content.translatesAutoresizingMaskIntoConstraints = false
    content.frame = holder.bounds
    holder.addSubview(content)
    NSLayoutConstraint.activate([
      content.topAnchor.constraint(equalTo: holder.topAnchor),
      content.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: holder.trailingAnchor)
    ])
  }
}
