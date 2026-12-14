import AppKit
import TheseusCore

/// The bottom panel: its rows on the left, each with its own controls, and the selected row's output on the right, split by a
/// divider that remembers where it was dragged.
final class PanelView: NSView, NSSplitViewDelegate {
  private let panel: BottomPanel
  private let list: PanelSourceList
  private let output: PanelOutput
  private let split = NSSplitView()
  private var following: Task<Void, Never>?
  private var placedDivider = false
  private static let listWidthKey = "BottomPanelListWidth"

  init(panel: BottomPanel) {
    self.panel = panel
    list = PanelSourceList(panel: panel)
    output = PanelOutput(panel: panel)
    super.init(frame: .zero)

    split.isVertical = true
    split.dividerStyle = .thin
    split.delegate = self
    split.addArrangedSubview(list)
    split.addArrangedSubview(output)
    // The output takes the panel's growth and the list keeps its width.
    split.setHoldingPriority(.defaultLow + 1, forSubviewAt: 0)
    split.translatesAutoresizingMaskIntoConstraints = false
    addSubview(split)
    NSLayoutConstraint.activate([
      split.topAnchor.constraint(equalTo: topAnchor),
      split.bottomAnchor.constraint(equalTo: bottomAnchor),
      split.leadingAnchor.constraint(equalTo: leadingAnchor),
      split.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])

    list.onSelect = { [unowned self] in refresh() }
    list.onOpen = { [unowned self] in focusOutput() }
    keepCurrent(self) { $0.refresh() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelView is built in code") }

  /// The divider goes where it was last dragged once the panel has a width, before a terminal's shell starts at the output's size.
  /// 170 pt of list leaves a terminal under the transcript about 80 columns.
  private func placeDivider() {
    guard !placedDivider, bounds.width > 0 else { return }

    placedDivider = true
    split.setPosition(UserDefaults.standard.object(forKey: Self.listWidthKey) as? Double ?? 170, ofDividerAt: 0)
    split.layoutSubtreeIfNeeded()
  }

  /// Only a drag of the divider carries its index.
  func splitViewDidResizeSubviews(_ notification: Notification) {
    guard placedDivider, notification.userInfo?["NSSplitViewDividerIndex"] != nil else { return }

    UserDefaults.standard.set(list.frame.width, forKey: Self.listWidthKey)
  }

  func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { 110 }

  func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { min(400, splitView.bounds.width / 2) }

  /// Shows the model's rows with the selected one's output, and reads a running server's log again each second.
  /// The keyboard stays in the panel when the terminal that had it goes.
  func refresh() {
    guard panel.isShown else { return }

    let hadFocus = output.terminalHasFocus

    placeDivider()

    list.refresh()
    output.refresh()

    if hadFocus, !output.terminalHasFocus { window?.makeFirstResponder(output.terminal ?? list.table) }

    guard panel.selectedServer?.isRunning == true else { return }

    following = following ?? Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(1))
      } catch {
        return
      }

      self?.following = nil
      self?.refresh()
    }
  }

  /// Gives a selected terminal the keyboard.
  func focusOutput() {
    refresh()

    if let terminal = output.terminal { window?.makeFirstResponder(terminal) }
  }
}
