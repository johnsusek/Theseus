import AppKit

/// The thin bar under the output. For a server: which lines show, its log file, and Stop or Start. For a terminal: Close.
final class PanelFooter: NSView {
  private let panel: BottomPanel
  private let filter = NSSegmentedControl(labels: [String(localized: .serverLogAll), String(localized: .serverLogErrors)], trackingMode: .selectOne, target: nil, action: nil)
  private lazy var openLog = panelButton("arrow.up.forward.square", String(localized: .serverLogOpenFile), target: self, action: #selector(openLogFile))
  private lazy var run = panelButton("stop.fill", String(localized: .serverStop), target: self, action: #selector(toggleServer))
  private let close = panelButton("xmark", String(localized: .terminalClose), target: nil, action: #selector(ProjectWindowController.closeTerminal(_:)))

  init(panel: BottomPanel) {
    self.panel = panel
    super.init(frame: .zero)
    filter.controlSize = .small
    filter.target = self
    filter.action = #selector(pickFilter)
    filter.setAccessibilityLabel(String(localized: .serverLogFilter))

    let bar = NSStackView()

    bar.addView(filter, in: .leading)

    for button in [openLog, run, close] { bar.addView(button, in: .trailing) }

    bar.spacing = 2
    bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
    bar.translatesAutoresizingMaskIntoConstraints = false
    addSubview(bar)
    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: topAnchor),
      bar.bottomAnchor.constraint(equalTo: bottomAnchor),
      bar.leadingAnchor.constraint(equalTo: leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelFooter is built in code") }

  func refresh() {
    let server = panel.selectedServer
    let title = String(localized: server?.isRunning == true ? .serverStop : .serverStart)

    for control in [filter, openLog, run] as [NSView] { control.isHidden = server == nil }

    close.isHidden = panel.selectedTerminal == nil
    filter.selectedSegment = panel.onlyErrors ? 1 : 0
    guard run.toolTip != title else { return }

    run.image = NSImage(systemSymbolName: server?.isRunning == true ? "stop.fill" : "play.fill", accessibilityDescription: title)
    run.toolTip = title
  }

  @objc private func pickFilter() { panel.onlyErrors = filter.selectedSegment == 1 }

  @objc private func openLogFile() {
    if let id = panel.rows.selectedId { panel.openLogFile(id) }
  }

  @objc private func toggleServer() {
    if let id = panel.rows.selectedId { panel.toggleServer(id) }
  }
}

/// A small symbol button for the panel's bars, bordered while the pointer is over it.
@MainActor
func panelButton(_ symbol: String, _ title: String, target: AnyObject?, action: Selector) -> NSButton {
  let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(), target: target, action: action)

  button.bezelStyle = .accessoryBarAction
  button.showsBorderOnlyWhileMouseInside = true
  button.controlSize = .small
  button.toolTip = title
  return button
}
