import AppKit
import TheseusCore

/// The bottom panel: its rows on the left, each with its own controls, and the selected row's output on the right.
final class PanelView: NSView {
  private let panel: BottomPanel
  private let list: PanelSourceList
  private let output: PanelOutput
  private let split = NSSplitView()
  private var following: Task<Void, Never>?
  private var placedDivider = false

  init(panel: BottomPanel) {
    self.panel = panel
    list = PanelSourceList(panel: panel)
    output = PanelOutput(panel: panel)
    super.init(frame: .zero)

    split.isVertical = true
    split.dividerStyle = .thin
    split.addArrangedSubview(list)
    split.addArrangedSubview(output)
    split.setHoldingPriority(.defaultLow + 10, forSubviewAt: 0)
    split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
    split.translatesAutoresizingMaskIntoConstraints = false
    addSubview(split)
    NSLayoutConstraint.activate([
      list.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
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

  /// The list starts 160 points wide once the panel first has a width.
  override func layout() {
    super.layout()
    guard !placedDivider, split.bounds.width > 0 else { return }

    placedDivider = true
    split.setPosition(160, ofDividerAt: 0)
  }

  /// Shows the model's rows with the selected one's output, and reads a running server's log again each second.
  /// The keyboard stays in the panel when the terminal that had it goes.
  func refresh() {
    guard panel.isShown else { return }

    let hadFocus = output.terminalHasFocus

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
