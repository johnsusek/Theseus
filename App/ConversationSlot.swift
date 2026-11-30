import AppKit

/// Holds the conversation on screen, filling the space beside the sidebar, with the dev servers' log pane under it while that shows.
final class ConversationSlot: NSViewController, NSSplitViewDelegate {
  private static let logHeightKey = "ServerLogHeight"
  private let servers: WindowServers
  private let split = NSSplitView()
  private let holder = NSView()
  private let log: ServerLogPane

  init(servers: WindowServers, runner: PreviewServers) {
    self.servers = servers
    log = ServerLogPane(servers: servers, runner: runner)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConversationSlot is built in code") }

  override func loadView() {
    split.isVertical = false
    split.dividerStyle = .thin
    split.delegate = self
    split.addArrangedSubview(holder)
    // The conversation takes the window's growth and the log keeps its height.
    split.setHoldingPriority(.defaultLow - 1, forSubviewAt: 0)
    log.heightAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
    view = split
    keepCurrent(self) { $0.followLog() }
  }

  /// The log pane is in the split view only while it shows, at the height it was last dragged to: a split view keeps the divider of a
  /// hidden pane on screen.
  private func followLog() {
    let shows = servers.showsLog
    guard shows != (log.superview != nil) else { return }
    guard shows else { return log.removeFromSuperview() }

    split.addArrangedSubview(log)
    let height = UserDefaults.standard.object(forKey: Self.logHeightKey) as? Double ?? 180
    split.setPosition(split.bounds.height - height - split.dividerThickness, ofDividerAt: 0)
  }

  /// Only a drag of the divider carries its index.
  func splitViewDidResizeSubviews(_ notification: Notification) {
    guard notification.userInfo?["NSSplitViewDividerIndex"] != nil, log.superview != nil else { return }

    UserDefaults.standard.set(log.frame.height, forKey: Self.logHeightKey)
  }

  func show(_ child: NSViewController) {
    for old in children where old !== child {
      old.view.removeFromSuperview()
      old.removeFromParent()
    }

    guard child.parent !== self else { return }

    _ = view
    addChild(child)
    child.view.translatesAutoresizingMaskIntoConstraints = false
    child.view.frame = holder.bounds
    holder.addSubview(child.view)
    NSLayoutConstraint.activate([
      child.view.topAnchor.constraint(equalTo: holder.topAnchor),
      child.view.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
      child.view.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
      child.view.trailingAnchor.constraint(equalTo: holder.trailingAnchor)
    ])
  }
}
