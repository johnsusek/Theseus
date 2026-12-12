import AppKit
import TheseusCore

/// The bottom panel: its rows on the left, each with its own controls, and the selected row's output on the right.
final class PanelView: NSView {
  private let panel: BottomPanel
  private let list: PanelSourceList
  private let output: PanelOutput
  private var following: Task<Void, Never>?

  init(panel: BottomPanel) {
    self.panel = panel
    list = PanelSourceList(panel: panel)
    output = PanelOutput(panel: panel)
    super.init(frame: .zero)

    let divider = NSBox()
    divider.boxType = .separator

    for view in [list, output, divider] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    // 170 pt of list leaves a terminal under the transcript about 80 columns.
    NSLayoutConstraint.activate([
      list.topAnchor.constraint(equalTo: topAnchor),
      list.leadingAnchor.constraint(equalTo: leadingAnchor),
      list.widthAnchor.constraint(equalToConstant: 170),
      list.bottomAnchor.constraint(equalTo: bottomAnchor),
      divider.topAnchor.constraint(equalTo: topAnchor),
      divider.bottomAnchor.constraint(equalTo: bottomAnchor),
      divider.leadingAnchor.constraint(equalTo: list.trailingAnchor),
      divider.widthAnchor.constraint(equalToConstant: 1),
      output.topAnchor.constraint(equalTo: topAnchor),
      output.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
      output.trailingAnchor.constraint(equalTo: trailingAnchor),
      output.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    list.onSelect = { [unowned self] in refresh() }
    list.onOpen = { [unowned self] in focusOutput() }
    keepCurrent(self) { $0.refresh() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelView is built in code") }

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
      try? await Task.sleep(for: .seconds(1))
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
