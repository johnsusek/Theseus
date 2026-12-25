import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore
import TheseusUI

/// A project window's bottom panel: the servers of the conversation's project that have run, Claude's background shells in that
/// project while they run and the window's terminals as rows, the one whose output shows, and whether the panel is on screen. Hiding it
/// stops nothing, and it hides when its last row goes.
@MainActor
@Observable
final class BottomPanel: NSObject, NSMenuItemValidation {
  private(set) var rows = PanelRows()
  private(set) var isShown = false
  /// Whether a job's output shows only the lines that look like errors.
  var onlyErrors = false
  @ObservationIgnored private var terminals: [PanelRows.Source: EmbeddedTerminal] = [:]
  @ObservationIgnored private var listed: [PanelRows.Job] = []
  @ObservationIgnored private var listedShells: [BackgroundShell] = []
  @ObservationIgnored let servers: WindowServers
  @ObservationIgnored private let workspace: Workspace
  /// The window's project, which holds the sessions of its worktrees too.
  @ObservationIgnored private let project: URL

  var selectedTerminal: EmbeddedTerminal? { rows.selectedId.flatMap { terminals[$0] } }
  var selectedServer: PreviewServers.Run? { rows.selectedId.flatMap { server($0) } }

  /// The selected server's log or shell's output.
  var selectedLog: PanelLog? {
    if let server = selectedServer { return PanelLog(server, onlyErrors: onlyErrors) }

    guard case .shell(let taskId) = rows.selectedId, let running = runningShells.first(where: { $0.shell.taskId == taskId }), let engine = running.session.live?.engine else { return nil }

    return PanelLog(id: "shell/\(taskId)", source: .task(taskId, engine), header: running.shell.command, isRunning: true, onlyErrors: false)
  }

  /// The background shells of the project's conversations whose process is attached, with their conversations.
  private var runningShells: [(session: Session, shell: BackgroundShell)] {
    guard let record = workspace.projects.first(where: { $0.path.standardizedFileURL.path == project.standardizedFileURL.path }) else { return [] }

    return record.sessions.filter { $0.live?.isRunning == true }.flatMap { session in session.backgroundShells.map { (session, $0) } }
  }

  init(servers: WindowServers, workspace: Workspace, project: URL) {
    self.servers = servers
    self.workspace = workspace
    self.project = project
    super.init()
    keepCurrent(self) { $0.followServers() }
    keepCurrent(self) { $0.followShells() }
  }

  /// A background shell is a row while it runs.
  private func followShells() {
    let shells = runningShells.map(\.shell)
    guard shells != listedShells else { return }

    listedShells = shells
    rows.showShells(shells.map { ($0.taskId, $0.description) })

    if rows.list.isEmpty { isShown = false }
  }

  /// The project's latest server of each configuration is a row from its first start on.
  private func followServers() {
    let latest = servers.latest.map { PanelRows.Job(id: $0.job, isRunning: $0.isRunning) }
    guard latest != listed else { return }

    listed = latest
    rows.showJobs(latest)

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

    showLog(server.job)
  }

  /// Shows the panel on the output of the job, which has run.
  func showLog(_ job: PreviewServers.JobID) {
    followServers()
    isShown = true
    select(.job(job))
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { !servers.latest.isEmpty }

  /// Showing a job's output counts as seeing how it ended.
  private func seeSelectedServer() {
    if isShown { selectedServer?.dismiss() }
  }

  // MARK: Servers

  /// The project's latest run of the row's job, so a row follows its server through a restart.
  func server(_ id: PanelRows.Source) -> PreviewServers.Run? {
    guard case .job(let job) = id else { return nil }

    return servers.run(job)
  }

  /// Stop, or Start once the server is not running. A click on a row that showed the server `shownRunning` does nothing once the
  /// server has since stopped or started, so a Start click can't stop a server that restarted under it.
  func toggleServer(_ id: PanelRows.Source, shownRunning: Bool) {
    guard let run = server(id), run.isRunning == shownRunning else { return }

    servers.toggle(run.job)
  }

  func openLogFile(_ id: PanelRows.Source) {
    if let server = server(id) { NSWorkspace.shared.open(server.log) }
  }

  // MARK: Shells

  /// Shows the panel on the output of the background shell that the tool call started, while it runs.
  func showShell(toolUseId: String) {
    followShells()
    guard let shell = listedShells.first(where: { $0.toolUseId == toolUseId }) else { return }

    isShown = true
    select(.shell(shell.taskId))
  }

  func stopShell(_ id: PanelRows.Source) {
    guard case .shell(let taskId) = id, let live = runningShells.first(where: { $0.shell.taskId == taskId })?.session.live else { return }

    Task { [weak window = servers.window] in
      do {
        try await live.engine.stopTask(taskId)
      } catch {
        showError(error, as: String(localized: .panelShellStopFailed), on: window)
      }
    }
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
    terminals[id]?.onDismiss = { [weak self] in self?.closeTerminal(id) }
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
