import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

/// The pane's root view, which reports when it shows again after another section's pane.
private final class ConfigPaneView: NSView {
  var onUnhide: () -> Void = {}

  override func viewDidUnhide() {
    super.viewDidUnhide()
    onUnhide()
  }
}

/// The pane of Skills, Memories, Instructions, Plugins or MCP Servers: a table of the section's items at user scope and in every project,
/// over the selected item's file, read-only. It reads them again when it shows and when the window comes forward. An MCP server's status
/// and tools come from a conversation running in its project.
@Observable
final class ProjectsConfigPane: NSViewController, ProjectsPane {
  @ObservationIgnored unowned let app: AppDelegate
  let section: ProjectsSection
  /// Every item, before the search field narrows them.
  private var rows: [ConfigRow] = []
  @ObservationIgnored private var query = ""
  @ObservationIgnored private let table: ConfigTable
  @ObservationIgnored private let detail = ConfigDetail()
  @ObservationIgnored private(set) var detailItem: NSSplitViewItem?
  /// The read in progress, cancelled by a newer one so an older read never lands last.
  @ObservationIgnored private var reading: Task<Void, Never>?

  init(app: AppDelegate, section: ProjectsSection) {
    self.app = app
    self.section = section
    table = ConfigTable(section: section)
    super.init(nibName: nil, bundle: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    reload()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsConfigPane is built in code") }

  isolated deinit {
    reading?.cancel()
  }

  override func loadView() {
    let root = ConfigPaneView()
    let split = NSSplitViewController()
    let tableItem = NSSplitViewItem(viewController: table)
    let detailItem = NSSplitViewItem(viewController: detail)

    split.splitView.isVertical = false
    split.splitView.dividerStyle = .thin
    tableItem.minimumThickness = 120
    detailItem.minimumThickness = 160
    split.addSplitViewItem(tableItem)
    split.addSplitViewItem(detailItem)
    self.detailItem = detailItem
    split.splitView.autosaveName = "ProjectsConfigSplit.\(section.rawValue)"
    addChild(split)
    split.view.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(split.view)
    NSLayoutConstraint.activate([
      split.view.topAnchor.constraint(equalTo: root.topAnchor),
      split.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      split.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      split.view.trailingAnchor.constraint(equalTo: root.trailingAnchor)
    ])
    view = root

    root.onUnhide = { [unowned self] in reload() }
    table.onSelect = { [unowned self] in detail.show(table.selected) }
    table.onOpen = { [unowned self] in open($0) }
    table.onReveal = { [unowned self] in reveal($0) }
    relist()
  }

  var badge: Int? { rows.count }

  var subtitle: String { section.count(rows.count) }

  func find(_ text: String) {
    guard text != query else { return }

    query = text
    relist()
  }

  @objc private func windowBecameKey(_ notification: Notification) {
    guard (notification.object as? NSWindow)?.windowController is ProjectsWindowController else { return }

    reload()
  }

  private func reload() {
    reading?.cancel()
    let projects = app.workspace.projects.map(\.path)
    let transcripts = app.workspace.projectsDirectory

    reading = Task { [weak self, section] in
      let reports = section == .mcpServers ? await self?.serverReports() ?? [:] : [:]
      let rows = await Task.detached { ConfigRow.read(section, projects: projects, transcripts: transcripts, reports: reports) }.value
      guard let self, !Task.isCancelled, rows != self.rows else { return }

      self.rows = rows
      relist()
    }
  }

  /// What a running conversation in each project reports about its MCP servers, by project path.
  private func serverReports() async -> [String: [McpServerStatus]] {
    var reports: [String: [McpServerStatus]] = [:]

    for project in app.workspace.projects {
      guard let live = project.sessions.lazy.compactMap(\.live).first(where: { $0.isRunning && $0.initializeInfo != nil }) else { continue }

      do {
        reports[project.path.path] = try await live.engine.mcpStatus()
      } catch {
        log.error("Could not read the MCP servers of \(project.path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }

    return reports
  }

  /// Lists the items the search field leaves, matching name, detail or project.
  private func relist() {
    guard isViewLoaded else { return }

    table.show(query.isEmpty ? rows : rows.filter { $0.name.localizedStandardContains(query) || $0.detail.localizedStandardContains(query) || $0.projectName.localizedStandardContains(query) })
    detail.show(table.selected)
  }

  /// Shows the file in its project's Viewer; an item every project shares shows in Finder.
  private func open(_ row: ConfigRow) {
    guard let file = row.file else { return }
    guard let project = row.project else { return reveal(row) }

    app.showProject(at: project).current?.showInViewer(.file(file))
  }

  private func reveal(_ row: ConfigRow) {
    guard let file = row.file else { return }

    NSWorkspace.shared.activateFileViewerSelecting([file])
  }
}
