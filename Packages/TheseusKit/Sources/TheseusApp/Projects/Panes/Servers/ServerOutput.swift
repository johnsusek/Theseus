import AppKit
import TheseusCore

/// Tells its owner each time it comes on screen: into its window, or shown again with the pane it is in.
private final class ShowingView: NSView {
  var onShow: () -> Void = {}

  override func viewDidMoveToWindow() {
    if window != nil { onShow() }
  }

  override func viewDidUnhide() { onShow() }
}

/// Under the Run table: the selected server's or task's output as the bottom panel shows it, following it while it runs, or a line saying
/// why there is none.
final class ServerOutput: NSViewController, PanelOutputSource {
  let selectedTerminal: EmbeddedTerminal? = nil
  let isShown = true
  private(set) var selectedServer: PreviewServers.Run?
  var selectedLog: PanelLog? { selectedServer.map { PanelLog($0, onlyErrors: false) } }
  private lazy var output = PanelOutput(panel: self)
  private let note = NSTextField(wrappingLabelWithString: "")
  private var following: Task<Void, Never>?
  /// The pane came on screen.
  var onShow: () -> Void = {}

  override func loadView() {
    let root = ShowingView()
    root.onShow = { [unowned self] in
      onShow()
      refresh()
    }
    note.font = .preferredFont(forTextStyle: .title3)
    note.textColor = .secondaryLabelColor
    note.alignment = .center

    for view in [output, note] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      output.topAnchor.constraint(equalTo: root.topAnchor),
      output.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      output.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      output.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      note.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      note.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      note.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = root
  }

  /// Shows the server's latest run, or why there is nothing to show.
  func show(_ server: ProjectsServer?) {
    loadViewIfNeeded()
    selectedServer = server?.entry.run
    note.stringValue = server.map { $0.problem ?? String(localized: .projectsServersNoOutput) } ?? String(localized: .projectsServersNoSelection)
    note.isSelectable = server?.problem != nil
    note.isHidden = selectedServer != nil
    output.isHidden = selectedServer == nil
    refresh()
  }

  /// Reads the log again each second while the server runs and the pane is on screen, as the bottom panel does.
  func refresh() {
    guard view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor else { return }

    output.refresh()

    guard selectedServer?.isRunning == true else { return }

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
}
