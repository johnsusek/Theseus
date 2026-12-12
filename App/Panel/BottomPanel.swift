import AppKit
import Observation
import TheseusCore

/// A project window's bottom panel: the servers of the conversation's project that have run and the window's terminals as rows, the
/// one whose output shows, and whether the panel is on screen. Hiding it stops nothing, and it hides when its last row goes.
@MainActor
@Observable
final class BottomPanel: NSObject, NSMenuItemValidation {
  private(set) var rows = PanelRows()
  private(set) var isShown = false
  /// Whether a server's output shows only the lines that look like errors.
  var onlyErrors = false
  @ObservationIgnored private var terminals: [PanelRows.Source: EmbeddedTerminal] = [:]
  @ObservationIgnored private var listed: [PanelRows.Server] = []
  @ObservationIgnored private let servers: WindowServers
  @ObservationIgnored private let runner: PreviewServers

  var selectedTerminal: EmbeddedTerminal? { rows.selectedId.flatMap { terminals[$0] } }
  var selectedServer: PreviewServers.Server? { rows.selectedId.flatMap { server($0) } }

  init(servers: WindowServers, runner: PreviewServers) {
    self.servers = servers
    self.runner = runner
    super.init()
    keepCurrent(self) { $0.followServers() }
  }

  /// The project's latest server of each configuration is a row from its first start on.
  private func followServers() {
    let latest = servers.latest.map { PanelRows.Server(name: $0.name, isRunning: $0.isRunning) }
    guard latest != listed else { return }

    listed = latest
    rows.showServers(latest)

    if rows.list.isEmpty { isShown = false }
  }

  // MARK: Showing

  /// View > Show Bottom Panel. A panel with no rows opens a terminal in `directory`.
  func toggle(in directory: URL) {
    if isShown { return isShown = false }

    if rows.list.isEmpty { return newTerminal(in: directory) }

    isShown = true
    seeSelectedServer()
  }

  func select(_ id: PanelRows.Source) {
    if id != rows.selectedId { rows.select(id) }

    seeSelectedServer()
  }

  /// Servers > Show Log: the output of the selected server, else of the one that started last.
  @objc func showServerLog(_ sender: Any?) {
    guard let server = selectedServer ?? servers.latest.max(by: { $0.started < $1.started }) else { return }

    showLog(server.name)
  }

  /// Shows the panel on the output of the server `name`, which has run.
  func showLog(_ name: String) {
    followServers()
    isShown = true
    select(.server(name))
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { !servers.latest.isEmpty }

  /// Showing a server's output counts as seeing how it ended.
  private func seeSelectedServer() {
    if isShown { selectedServer?.dismiss() }
  }

  // MARK: Servers

  /// The project's latest server of the row's name, so a row follows its server through a restart.
  func server(_ id: PanelRows.Source) -> PreviewServers.Server? {
    guard case .server(let name) = id, let project = servers.project else { return nil }

    return runner.server(named: name, in: project)
  }

  /// Stop, or Start once the server is not running.
  func toggleServer(_ id: PanelRows.Source) {
    guard let server = server(id) else { return }

    if server.isRunning { return runner.stop(server) }

    Task { await servers.start(server.name) }
  }

  func openLogFile(_ id: PanelRows.Source) {
    if let server = server(id) { NSWorkspace.shared.open(server.log) }
  }

  // MARK: Terminals

  /// Adds a terminal row, selected, and shows the panel. `onFinish` gets the terminal's text and exit status when its shell ends on its
  /// own, not when its row is closed.
  func newTerminal(in directory: URL, code: String? = nil, onFinish: ((_ output: String, _ status: Int32?) -> Void)? = nil) {
    let id = rows.addTerminal(named: PanelRows.commandTitle(code) ?? String(localized: .terminalTitle))

    terminals[id] = EmbeddedTerminal(directory: directory, code: code) { [weak self] output, status in
      guard let self, terminals[id] != nil else { return }

      rows.end(id)
      onFinish?(output, status)
    }
    isShown = true
  }

  /// Ends the terminal's shell and removes its row.
  func closeTerminal(_ id: PanelRows.Source) {
    guard let terminal = terminals.removeValue(forKey: id) else { return }

    terminal.close()
    rows.close(id)

    if rows.list.isEmpty { isShown = false }
  }

  func closeTerminals() {
    for id in Array(terminals.keys) { closeTerminal(id) }
  }
}
