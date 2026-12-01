import AppKit

/// The selected row's output: a server's last lines, selectable and following new output while scrolled to the end, or a terminal.
final class PanelOutput: NSView {
  /// The terminal on screen.
  private(set) var terminal: EmbeddedTerminal?
  private let panel: BottomPanel
  private let scroll = NSTextView.scrollableTextView()
  /// The server and filter the text is from. A change of either shows the end of the new text.
  private var logServer: String?
  private var logOnlyErrors = false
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

  /// A terminal's shell starts the first time it shows, once the view has its size on screen.
  func refresh() {
    let selected = panel.selectedTerminal
    let server = panel.selectedServer
    guard window != nil else { return }

    if selected !== terminal {
      terminal?.removeFromSuperview()
      terminal = selected

      if let selected {
        layoutSubtreeIfNeeded()
        selected.frame = bounds
        addSubview(selected)
        selected.start()
      }
    }

    scroll.isHidden = selected != nil
    guard let server else { return }

    let output = panel.logText(server)
    let isNewLog = server.id != logServer || panel.onlyErrors != logOnlyErrors
    guard isNewLog || text.string != output else { return }

    let followsEnd = isNewLog || scroll.contentView.bounds.maxY >= text.frame.maxY - 4

    logServer = server.id
    logOnlyErrors = panel.onlyErrors
    text.string = output

    if followsEnd { text.scrollToEndOfDocument(nil) }
  }
}
