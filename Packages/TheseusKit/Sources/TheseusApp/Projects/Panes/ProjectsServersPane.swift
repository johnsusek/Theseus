import AppKit
import TheseusCore
import TheseusUI

/// The Run row's pane: every project's launch.json servers and tasks.json tasks over the selected one's output. A project a window
/// shows follows its files live; FSEvents can't watch them all, so every other one is read again when the pane comes on screen and
/// when the window becomes key.
final class ProjectsServersPane: NSSplitViewController, SectionPane,SearchableSection {
  private let services: AppServices
  private let table = PaneTable.servers()
  private let output = ServerOutput()
  /// The servers and tasks of each project no window watches, by path, as last read.
  private var scanned: [String: PreviewServers.Offer] = [:]
  private var runner: PreviewServers { services.previewServers }

  init(services: AppServices) {
    self.services = services
    super.init(nibName: nil, bundle: nil)
    // The sidebar's count reads every project's servers and tasks before the pane first shows.
    scan()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsServersPane is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    stack(table, over: output, autosaveName: "ProjectsServersOutput")
    table.onSelect = { [unowned self] in output.show(table.selected) }
    table.onOpen = { [unowned self] in activate($0) }
    table.symbol = ProjectsSection.run.symbol
    table.menuItems = { [unowned self] in menuItems($0) }
    output.onShow = { [unowned self] in scan() }
    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)

    // The rows show outside this observation, which follows only what they list.
    keepCurrent(self) { pane in
      let rows = pane.rows(matching: "", in: pane.scope)
      Task { @MainActor [weak pane] in pane?.show(rows) }
    }
  }

  var scope: String? {
    didSet {
      if scope != oldValue, isViewLoaded { show(rows(matching: "", in: scope)) }
    }
  }

  func count(in path: String?) -> Int? { rows(matching: "", in: path).count }

  var rowTable: RowSelecting { table }

  var subtitle: String { String(localized: .projectsServersRunning(count: runningCount)) }

  private var runningCount: Int { runner.runs.filter { $0.isRunning && (scope == nil || $0.project.path == scope) }.count }

  func searchItems(matching query: String) -> [SearchItem] { rows(matching: query, in: nil).map(SearchItem.server) }

  /// The servers and tasks of the project at `project`, or of every project when nil, whose name or project matches `query`.
  private func rows(matching query: String, in project: String?) -> [ProjectsServer] {
    let servers = projectsServers(services.workspace.projects, runner: runner, scanned: scanned).filter { project == nil || $0.project.path == project }
    guard !query.isEmpty else { return servers }

    return servers.filter { $0.name.localizedStandardContains(query) || $0.projectName.localizedStandardContains(query) }
  }

  private func show(_ rows: [ProjectsServer]) {
    table.show(rows)
    output.show(table.selected)
  }

  @objc private func windowBecameKey(_ notification: Notification) {
    guard isViewLoaded, notification.object as? NSWindow === view.window, !view.isHiddenOrHasHiddenAncestor else { return }

    scan()
    output.refresh()
  }

  /// Reads the launch.json and tasks.json of every project no window watches.
  private func scan() {
    let watched = Set(runner.offers.keys.map(\.path))
    var found: [String: PreviewServers.Offer] = [:]

    for project in services.workspace.projects where !watched.contains(project.path.path) && !isFolderless(project.path) {
      let offer = PreviewServers.offer(in: project.path)

      if let problem = offer.problem { log.error("Servers and tasks of \(project.path.path, privacy: .public) not read: \(problem, privacy: .public)") }

      if offer != PreviewServers.Offer() { found[project.path.path] = offer }
    }

    guard found != scanned else { return }

    scanned = found

    if isViewLoaded { show(rows(matching: "", in: scope)) }
  }

  // MARK: Commands

  /// Start or Stop and Restart, then a server's Open Page and Copy Address. A file that can't be read has none.
  private func menuItems(_ server: ProjectsServer) -> [NSMenuItem] {
    guard server.problem == nil else { return [] }

    let isRunning = server.entry.isRunning
    var items = [item(isRunning ? .serverStop : .serverStart, isRunning ? #selector(stopServer(_:)) : #selector(startServer(_:)), server)]

    if isRunning { items.append(item(.serverRestart, #selector(restartServer(_:)), server)) }

    guard !server.job.isTask else { return items }

    items.append(.separator())

    if server.entry.state == .running { items.append(item(.serverOpenPageCommand, #selector(openServerPage(_:)), server)) }

    return items + [item(.serverCopyAddress, #selector(copyServerAddress(_:)), server)]
  }

  private func item(_ title: LocalizedStringResource, _ action: Selector, _ server: ProjectsServer) -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
    item.target = self
    item.representedObject = server
    return item
  }

  /// A double-click or Return opens a running server's page and starts a stopped server or task. A running task's output already
  /// shows under the table.
  private func activate(_ server: ProjectsServer) {
    guard server.problem == nil else { return }

    if server.entry.state == .running, !server.job.isTask { return openPage(server) }

    if !server.entry.isRunning { start(server) }
  }

  /// A start that fails once it has a run says why in that run's output; one that fails before gets a sheet. A task asks for its
  /// values first, and `running`, the run a restart replaces, stops only once they are given.
  private func start(_ server: ProjectsServer, replacing running: PreviewServers.Run? = nil) {
    let previous = latestRun(server)

    Task {
      do {
        let values = server.job.isTask ? try await askTaskValues(server.name, in: server.project, on: view.window) : [:]
        guard let values else { return }

        if let running {
          runner.stop(running)
          await runner.wait(for: running, limit: .seconds(10))
        }

        switch server.job {
        case .server(let name): _ = try await runner.start(name, in: server.project)
        case .task(let name): _ = try await runner.runTask(name, in: server.project, values: values)
        }
      } catch {
        guard latestRun(server) === previous, let window = view.window else { return }

        let alert = NSAlert()
        alert.messageText = String(localized: .serverStartFailed(server: server.name))
        alert.informativeText = error.localizedDescription
        _ = await alert.beginSheetModal(for: window)
      }
    }
  }

  /// The server's or task's newest run, which a menu opened before a restart no longer holds.
  private func latestRun(_ server: ProjectsServer) -> PreviewServers.Run? {
    runner.runs.last { $0.project.path == server.project.path && $0.job == server.job }
  }

  /// The page in the Viewer of the project's window, which comes forward.
  private func openPage(_ server: ProjectsServer) {
    guard let url = latestRun(server)?.url else { return }

    services.windows.showProject(at: server.project).current?.showInViewer(.page(url.absoluteString))
  }

  private func server(_ sender: NSMenuItem) -> ProjectsServer? { sender.representedObject as? ProjectsServer }

  /// A menu left open can be stale, so a server that runs by now stays as it is.
  @objc private func startServer(_ sender: NSMenuItem) {
    guard let server = server(sender), latestRun(server)?.isRunning != true else { return }

    start(server)
  }

  @objc private func stopServer(_ sender: NSMenuItem) {
    if let run = server(sender).flatMap(latestRun) { runner.stop(run) }
  }

  @objc private func restartServer(_ sender: NSMenuItem) {
    guard let server = server(sender), let run = latestRun(server) else { return }

    start(server, replacing: run)
  }

  @objc private func openServerPage(_ sender: NSMenuItem) {
    if let server = server(sender) { openPage(server) }
  }

  @objc private func copyServerAddress(_ sender: NSMenuItem) {
    if let address = server(sender).flatMap({ latestRun($0)?.url?.absoluteString ?? $0.entry.address }) { copyToPasteboard(address) }
  }
}
