import AppKit
import TheseusCore
import TheseusUI

/// The Servers row's pane: every project's launch.json servers over the selected one's output. A project a window shows follows its
/// launch.json live; FSEvents can't watch them all, so every other one is read again when the pane comes on screen and when the
/// window becomes key.
final class ProjectsServersPane: NSSplitViewController, ScopedPane, SearchableSection {
  private let services: AppServices
  private let table = PaneTable.servers()
  private let output = ServerOutput()
  /// The launch.json of each project no window watches, by path, as last read.
  private var scanned: [String: PreviewServers.Offer] = [:]
  private var query = ""
  private var runner: PreviewServers { services.previewServers }

  init(services: AppServices) {
    self.services = services
    super.init(nibName: nil, bundle: nil)
    // The sidebar's count reads every project's servers before the pane first shows.
    scan()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsServersPane is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    stack(table, over: output, autosaveName: "ProjectsServersOutput")
    table.onSelect = { [unowned self] in output.show(table.selected) }
    table.onOpen = { [unowned self] in activate($0) }
    table.menuItems = { [unowned self] in menuItems($0) }
    output.onShow = { [unowned self] in scan() }
    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)

    // The rows show outside this observation, which follows only what they list.
    keepCurrent(self) { pane in
      let rows = pane.rows(matching: pane.query, in: pane.scope)
      Task { @MainActor [weak pane] in pane?.show(rows) }
    }
  }

  var scope: String? {
    didSet {
      if scope != oldValue, isViewLoaded { show(rows(matching: query, in: scope)) }
    }
  }

  func count(in path: String?) -> Int? { rows(matching: "", in: path).count }

  var rowTable: RowSelecting { table }

  var subtitle: String { String(localized: .projectsServersRunning(count: runningCount)) }

  private var runningCount: Int { runner.runs.filter { $0.isRunning && !$0.job.isTask && (scope == nil || $0.project.path == scope) }.count }

  func find(_ text: String) {
    guard text != query else { return }

    query = text

    if isViewLoaded { show(rows(matching: query, in: scope)) }
  }

  func searchItems(matching query: String) -> [SearchItem] { rows(matching: query, in: nil).map(SearchItem.server) }

  /// The servers of the project at `project`, or of every project when nil, whose name or project matches `query`.
  private func rows(matching query: String, in project: String?) -> [ProjectsServer] {
    let servers = projectsServers(services.workspace.projects.filter { project == nil || $0.path.path == project }, runner: runner, scanned: scanned)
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

  /// Reads the launch.json of every project no window watches.
  private func scan() {
    let watched = Set(runner.offers.keys.map(\.path))
    var found: [String: PreviewServers.Offer] = [:]

    for project in services.workspace.projects where !watched.contains(project.path.path) {
      guard FileManager.default.fileExists(atPath: LaunchFiles(project.path).launchFile.path) else { continue }

      do {
        found[project.path.path] = PreviewServers.Offer(configurations: try LaunchFiles(project.path).configurations())
      } catch {
        log.error("launch.json of \(project.path.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
        found[project.path.path] = PreviewServers.Offer(problem: error.localizedDescription)
      }
    }

    guard found != scanned else { return }

    scanned = found

    if isViewLoaded { show(rows(matching: query, in: scope)) }
  }

  // MARK: Commands

  /// Start or Stop and Restart, then Open Page and Copy Address. A launch.json that can't be read has none.
  private func menuItems(_ server: ProjectsServer) -> [NSMenuItem] {
    guard server.problem == nil else { return [] }

    let isRunning = server.entry.isRunning
    var items = [item(isRunning ? .serverStop : .serverStart, isRunning ? #selector(stopServer(_:)) : #selector(startServer(_:)), server)]

    if isRunning { items.append(item(.serverRestart, #selector(restartServer(_:)), server)) }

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

  /// A double-click or Return opens a running server's page and starts a stopped one.
  private func activate(_ server: ProjectsServer) {
    guard server.problem == nil else { return }

    if server.entry.state == .running { return openPage(server) }

    if !server.entry.isRunning { start(server) }
  }

  /// A start that fails once it has a run says why in that run's output; one that fails before gets a sheet.
  private func start(_ server: ProjectsServer) {
    let previous = latestRun(server)

    Task {
      do {
        _ = try await runner.start(server.name, in: server.project)
      } catch {
        guard latestRun(server) === previous, let window = view.window else { return }

        let alert = NSAlert()
        alert.messageText = String(localized: .serverStartFailed(server: server.name))
        alert.informativeText = error.localizedDescription
        _ = await alert.beginSheetModal(for: window)
      }
    }
  }

  /// The server's newest run, which a menu opened before a restart no longer holds.
  private func latestRun(_ server: ProjectsServer) -> PreviewServers.Run? {
    runner.runs.last { $0.project.path == server.project.path && $0.job == .server(server.name) }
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

    Task {
      runner.stop(run)
      await runner.wait(for: run, limit: .seconds(10))
      start(server)
    }
  }

  @objc private func openServerPage(_ sender: NSMenuItem) {
    if let server = server(sender) { openPage(server) }
  }

  @objc private func copyServerAddress(_ sender: NSMenuItem) {
    if let address = server(sender).flatMap({ latestRun($0)?.url?.absoluteString ?? $0.entry.address }) { copyToPasteboard(address) }
  }
}
