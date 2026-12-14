import AppKit
import TheseusCore

/// The selected row's output: a server's last lines, selectable and following new output while scrolled to the end, or a terminal.
final class PanelOutput: NSView {
  /// The terminal on screen.
  private(set) var terminal: EmbeddedTerminal?
  private let panel: BottomPanel
  private let scroll = NSTextView.scrollableTextView()
  /// The server and filter the text is from. A change of either shows the end of the new text.
  private struct LogSelection: Equatable {
    let server: String
    let onlyErrors: Bool
  }

  private var logSelection: LogSelection?
  private var displayedLog: LogSelection?
  private var readingLog: Task<Void, Never>?
  private var text: NSTextView { scroll.documentView as! NSTextView }

  var terminalHasFocus: Bool { terminal.map { ($0.window?.firstResponder as? NSView)?.isDescendant(of: $0) == true } ?? false }

  init(panel: BottomPanel) {
    self.panel = panel
    super.init(frame: .zero)
    text.isEditable = false
    text.isRichText = false
    text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    text.textContainerInset = NSSize(width: 4, height: 6)
    text.setAccessibilityLabel(String(localized: .serverLogOutput))
    scroll.hasHorizontalScroller = false
    scroll.borderType = .noBorder
    scroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: topAnchor),
      scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelOutput is built in code") }

  override func draw(_ dirtyRect: NSRect) {
    guard let terminal else { return }

    terminal.nativeBackgroundColor.setFill()
    dirtyRect.fill()
  }

  /// A terminal's shell starts the first time it shows, once the view has its size on screen.
  func refresh() {
    let selected = panel.selectedTerminal
    let server = panel.selectedServer
    guard window != nil else { return }

    if selected !== terminal {
      terminal?.removeFromSuperview()
      terminal = selected

      needsDisplay = true

      if let selected {
        layoutSubtreeIfNeeded()
        // A margin like the log's, filled with the terminal's background by `draw`.
        selected.frame = bounds.insetBy(dx: 8, dy: 4)
        addSubview(selected)
        selected.start()
      }
    }

    scroll.isHidden = selected != nil
    let selection = server.map { LogSelection(server: $0.id, onlyErrors: panel.onlyErrors) }

    if logSelection != selection {
      readingLog?.cancel()
      readingLog = nil
      logSelection = selection
    }

    guard let selection, let server, readingLog == nil else { return }

    readingLog = Task { [weak self, file = server.log, commandLine = server.commandLine] in
      var output = await PreviewServers.readLog(file, lines: 500, onlyErrors: selection.onlyErrors, search: nil)
      // The command stays the first line when the log's start is cut off or filtered out.
      if let commandLine, !output.hasPrefix(commandLine + "\n") { output = commandLine + "\n" + output }

      guard !Task.isCancelled, let self else { return }

      readingLog = nil
      guard panel.isShown, panel.selectedServer?.id == selection.server, panel.onlyErrors == selection.onlyErrors else { return }

      show(output, for: selection)
    }
  }

  private func show(_ output: String, for selection: LogSelection) {
    let isNewLog = selection != displayedLog
    guard isNewLog || text.string != output else { return }

    let followsEnd = isNewLog || scroll.contentView.bounds.maxY >= text.frame.maxY - 4

    displayedLog = selection
    text.string = output

    if followsEnd { text.scrollToEndOfDocument(nil) }
  }
}
