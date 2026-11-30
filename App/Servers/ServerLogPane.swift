import AppKit

/// The pane under the conversation that shows one dev server's output: a pop-up of the servers that have run, buttons that open the
/// log file and hide the pane, and the server's last lines, selectable and following new output while scrolled to the end.
final class ServerLogPane: NSView {
  private unowned let servers: WindowServers
  private unowned let runner: PreviewServers
  private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
  private let scroll = NSTextView.scrollableTextView()
  private var listed: [String] = []
  private var following: Task<Void, Never>?
  private var text: NSTextView { scroll.documentView as! NSTextView }

  init(servers: WindowServers, runner: PreviewServers) {
    self.servers = servers
    self.runner = runner
    super.init(frame: .zero)
    picker.isBordered = false
    picker.controlSize = .small
    picker.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    picker.target = self
    picker.action = #selector(pick)
    picker.setAccessibilityLabel(String(localized: .serverLogPicker))
    text.isEditable = false
    text.isRichText = false
    text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    text.textContainerInset = NSSize(width: 4, height: 6)
    text.setAccessibilityLabel(String(localized: .serverLogOutput))
    scroll.hasHorizontalScroller = false
    scroll.borderType = .noBorder

    let header = NSStackView(views: [picker])
    header.addView(button("arrow.up.forward.square", String(localized: .serverLogOpenFile), #selector(openFile)), in: .trailing)
    header.addView(button("xmark", String(localized: .serverHideLog), #selector(hide)), in: .trailing)
    header.spacing = 2
    header.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)

    for view in [header, scroll] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: topAnchor),
      header.leadingAnchor.constraint(equalTo: leadingAnchor),
      header.trailingAnchor.constraint(equalTo: trailingAnchor),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    keepCurrent(self) { $0.refresh() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ServerLogPane is built in code") }

  private func button(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
    let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(), target: self, action: action)
    button.bezelStyle = .accessoryBarAction
    button.showsBorderOnlyWhileMouseInside = true
    button.controlSize = .small
    button.toolTip = title
    return button
  }

  /// Reads the log only while the pane shows, and again each second while its server runs.
  private func refresh() {
    guard servers.showsLog, let logged = servers.logged else { return }

    let ran = servers.latest.map(\.name)

    if ran != listed {
      listed = ran
      picker.removeAllItems()
      picker.addItems(withTitles: ran)
    }

    picker.selectItem(withTitle: logged.name)
    show(runner.logText(logged, lines: 500, onlyErrors: false, search: nil))

    if logged.isRunning { following = following ?? Task { [weak self] in try? await Task.sleep(for: .seconds(1)); self?.following = nil; self?.refresh() } }
  }

  private func show(_ output: String) {
    guard text.string != output else { return }

    let followsEnd = scroll.contentView.bounds.maxY >= text.frame.maxY - 4
    text.string = output

    if followsEnd { text.scrollToEndOfDocument(nil) }
  }

  @objc private func pick() {
    guard let project = servers.project, let name = picker.titleOfSelectedItem, let server = runner.server(named: name, in: project) else { return }

    servers.showLog(server)
  }

  @objc private func openFile() {
    if let server = servers.logged { NSWorkspace.shared.open(server.log) }
  }

  @objc private func hide() { servers.toggleServerLog(nil) }
}
