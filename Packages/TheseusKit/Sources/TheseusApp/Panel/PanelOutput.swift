import AppKit
import ClaudeEngine
import TheseusCore

/// A server's log or a background shell's output, under the command line that started it when there is one.
struct PanelLog {
  enum Source: Sendable {
    case file(URL)
    /// A background shell's output, which its session's CLI reads by task id.
    case task(String, ClaudeSession)
  }

  let id: String
  let source: Source
  let header: String?
  let isRunning: Bool
  /// Shows only the lines that look like errors.
  let onlyErrors: Bool
}

extension PanelLog {
  @MainActor
  init(_ server: PreviewServers.Run, onlyErrors: Bool) {
    self.init(id: server.id, source: .file(server.log), header: server.commandLine, isRunning: server.isRunning, onlyErrors: onlyErrors)
  }
}

/// What a `PanelOutput` shows: a terminal, or a log, while it is on screen.
@MainActor
protocol PanelOutputSource: AnyObject {
  var selectedTerminal: EmbeddedTerminal? { get }
  var selectedLog: PanelLog? { get }
  var isShown: Bool { get }
}

extension BottomPanel: PanelOutputSource {}

/// The selected row's output: a server's last lines, selectable and following new output while scrolled to the end, or a terminal.
final class PanelOutput: NSView {
  /// The terminal on screen.
  private(set) var terminal: EmbeddedTerminal?
  private let panel: any PanelOutputSource
  private let scroll = NSScrollView()
  private let text = NSTextView()
  /// The server and filter the text is from. A change of either shows the end of the new text.
  private struct LogSelection: Equatable {
    let server: String
    let onlyErrors: Bool
  }

  /// The log file's size and date when it was last read, so a log that did not change is not read again.
  private struct LogStamp: Equatable {
    let size: UInt64
    let modified: Date
  }

  private var logSelection: LogSelection?
  private var displayedLog: LogSelection?
  private var shownStamp: LogStamp?
  private var readingLog: Task<Void, Never>?
  /// Set by the reader scrolling to the end and cleared by scrolling up, so a rewrap that moves the text keeps it.
  private var followsEnd = true

  var terminalHasFocus: Bool { terminal.map { ($0.window?.firstResponder as? NSView)?.isDescendant(of: $0) == true } ?? false }

  init(panel: any PanelOutputSource) {
    self.panel = panel
    super.init(frame: .zero)
    text.autoresizingMask = .width
    text.isVerticallyResizable = true
    text.textContainer?.widthTracksTextView = true
    text.isEditable = false
    text.isRichText = false
    text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    text.textContainerInset = NSSize(width: 4, height: 6)
    text.setAccessibilityLabel(String(localized: .serverLogOutput))
    scroll.documentView = text
    scroll.hasVerticalScroller = true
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
    NotificationCenter.default.addObserver(self, selector: #selector(readerScrolled), name: NSScrollView.didLiveScrollNotification, object: scroll)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PanelOutput is built in code") }

  @objc private func readerScrolled() { followsEnd = scroll.contentView.bounds.maxY >= text.frame.maxY - 4 }

  override func layout() {
    super.layout()

    if followsEnd, !scroll.isHidden { text.scrollToEndOfDocument(nil) }
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let terminal else { return }

    terminal.nativeBackgroundColor.setFill()
    dirtyRect.fill()
  }

  /// A terminal's shell starts the first time it shows, once the view has its size on screen.
  func refresh() {
    let selected = panel.selectedTerminal
    let server = panel.selectedLog
    guard window != nil else { return }

    if selected !== terminal {
      terminal?.removeFromSuperview()
      terminal = selected

      needsDisplay = true

      if let selected {
        addSubview(selected)
        // A margin like the log's, filled with the terminal's background by `draw`.
        NSLayoutConstraint.activate([
          selected.topAnchor.constraint(equalTo: topAnchor, constant: 4),
          selected.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
          selected.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
          selected.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        ])
        selected.start()
      }
    }

    scroll.isHidden = selected != nil
    let selection = server.map { LogSelection(server: $0.id, onlyErrors: $0.onlyErrors) }

    if logSelection != selection {
      readingLog?.cancel()
      readingLog = nil
      logSelection = selection
    }

    guard let selection, let server, readingLog == nil else { return }

    var stamp: LogStamp?

    if case .file(let file) = server.source {
      do {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        stamp = LogStamp(size: attributes[.size] as? UInt64 ?? 0, modified: attributes[.modificationDate] as? Date ?? .distantPast)
      } catch CocoaError.fileReadNoSuchFile {
      } catch {
        log.error("Log not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }

      guard selection != displayedLog || stamp != shownStamp else { return }
    }

    readingLog = Task { [weak self, source = server.source, commandLine = server.header] in
      var output: String

      switch source {
      case .file(let file):
        output = await ServerLog(file).tail(lines: 500, onlyErrors: selection.onlyErrors, search: nil)
      case .task(let taskId, let engine):
        do {
          output = try await engine.taskOutput(taskId).output
        } catch {
          log.error("Output of task \(taskId, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
          output = String(localized: .panelShellOutputFailed) + "\n" + error.localizedDescription
        }

        if output.isEmpty { output = String(localized: .panelShellNoOutput) }
      }

      // The command stays the first line when the log's start is cut off or filtered out.
      if let commandLine, !output.hasPrefix(commandLine + "\n") { output = commandLine + "\n" + output }

      guard !Task.isCancelled, let self else { return }

      readingLog = nil
      guard panel.isShown, panel.selectedLog.map({ LogSelection(server: $0.id, onlyErrors: $0.onlyErrors) }) == selection else { return }

      shownStamp = stamp
      show(output, for: selection)
    }
  }

  private func show(_ output: String, for selection: LogSelection) {
    let isNewLog = selection != displayedLog
    guard isNewLog || text.string != output else { return }

    if isNewLog { followsEnd = true }

    displayedLog = selection
    text.string = output

    if followsEnd { text.scrollToEndOfDocument(nil) }
  }
}
