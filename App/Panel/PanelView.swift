import AppKit

/// The bottom panel: its rows on the left over New Terminal, and the selected row's output on the right over a bar of its controls.
final class PanelView: NSView {
  private let panel: BottomPanel
  private let list: PanelSourceList
  private let output: PanelOutput
  private let footer: PanelFooter
  private var following: Task<Void, Never>?

  init(panel: BottomPanel) {
    self.panel = panel
    list = PanelSourceList(panel: panel)
    output = PanelOutput(panel: panel)
    footer = PanelFooter(panel: panel)
    super.init(frame: .zero)

    let add = NSStackView()
    let rules = (0..<3).map { _ in NSBox() }
    let (divider, listRule, footerRule) = (rules[0], rules[1], rules[2])

    add.addView(panelButton("plus", String(localized: .menuViewNewTerminal), target: nil, action: #selector(ProjectWindowController.newTerminal(_:))), in: .leading)
    add.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)

    for rule in rules { rule.boxType = .separator }

    for view in [list, add, output, footer] + rules as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    // 170 pt of list leaves a terminal under the transcript about 80 columns.
    NSLayoutConstraint.activate([
      list.topAnchor.constraint(equalTo: topAnchor),
      list.leadingAnchor.constraint(equalTo: leadingAnchor),
      list.widthAnchor.constraint(equalToConstant: 170),
      list.bottomAnchor.constraint(equalTo: listRule.topAnchor),
      listRule.leadingAnchor.constraint(equalTo: leadingAnchor),
      listRule.trailingAnchor.constraint(equalTo: list.trailingAnchor),
      listRule.heightAnchor.constraint(equalToConstant: 1),
      listRule.bottomAnchor.constraint(equalTo: add.topAnchor),
      add.leadingAnchor.constraint(equalTo: leadingAnchor),
      add.trailingAnchor.constraint(equalTo: list.trailingAnchor),
      add.bottomAnchor.constraint(equalTo: bottomAnchor),
      add.heightAnchor.constraint(equalTo: footer.heightAnchor),
      divider.topAnchor.constraint(equalTo: topAnchor),
      divider.bottomAnchor.constraint(equalTo: bottomAnchor),
      divider.leadingAnchor.constraint(equalTo: list.trailingAnchor),
      divider.widthAnchor.constraint(equalToConstant: 1),
      output.topAnchor.constraint(equalTo: topAnchor),
      output.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
      output.trailingAnchor.constraint(equalTo: trailingAnchor),
      output.bottomAnchor.constraint(equalTo: footerRule.topAnchor),
      footerRule.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
      footerRule.trailingAnchor.constraint(equalTo: trailingAnchor),
      footerRule.heightAnchor.constraint(equalToConstant: 1),
      footerRule.bottomAnchor.constraint(equalTo: footer.topAnchor),
      footer.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
      footer.trailingAnchor.constraint(equalTo: trailingAnchor),
      footer.bottomAnchor.constraint(equalTo: bottomAnchor),
      footer.heightAnchor.constraint(equalToConstant: 28)
    ])

    list.onSelect = { [unowned self] in refresh() }
    list.onOpen = { [unowned self] in focusOutput() }
    keepCurrent(self) { $0.refresh() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelView is built in code") }

  /// Shows the model's rows with the selected one's output and controls, and reads a running server's log again each second.
  /// The keyboard stays in the panel when the terminal that had it goes.
  func refresh() {
    guard panel.isShown else { return }

    let hadFocus = output.terminalHasFocus

    list.refresh()
    output.refresh()
    footer.refresh()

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
