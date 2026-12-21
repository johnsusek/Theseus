import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// The pane of Skills, Agents, Memories, Instructions, Plugins, MCP Servers, Hooks or Permissions: a table of the section's items at user scope and in every project,
/// over the selected item's file, read-only but for the switches of plugins and MCP servers. It reads them again when it shows and when the window comes forward. An MCP server's status
/// and tools come from a conversation running in its project.
@Observable
final class ProjectsConfigPane: NSSplitViewController, ProjectsPane {
  @ObservationIgnored private let services: AppServices
  let section: ProjectsSection
  /// Every item, before the search field narrows them.
  private var rows: [ConfigRow] = []
  @ObservationIgnored private var query = ""
  @ObservationIgnored private let table: PaneTable<ConfigRow>
  @ObservationIgnored private let detail = ConfigDetail()
  @ObservationIgnored let filterBar: PaneFilterBar?
  /// The read in progress, cancelled by a newer one so an older read never lands last.
  @ObservationIgnored private var reading: Task<Void, Never>?

  init(services: AppServices, section: ProjectsSection) {
    self.services = services
    self.section = section
    table = PaneTable.config(section)
    let filters = section.filters
    filterBar = filters.isEmpty ? nil : PaneFilterBar(filters)
    super.init(nibName: nil, bundle: nil)
    table.bar = filterBar
    filterBar?.onChange = { [unowned self] in relist() }
    stack(table, over: detail, autosaveName: "ProjectsConfigSplit.\(section.rawValue)")
    table.onSelect = { [unowned self] in detail.show(table.selected) }
    table.onOpen = { [unowned self] in open($0) }
    table.onSort = { [unowned self] in relist() }
    table.menuItems = { [unowned self] in menuItems($0) }

    if section == .plugins || section == .mcpServers { table.onToggle = { [unowned self] in toggle($0) } }

    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    reload()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsConfigPane is built in code") }

  isolated deinit {
    reading?.cancel()
  }

  func didShow() { reload() }

  var badge: Int? { rows.count }

  var rowTable: RowSelecting { table }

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

  /// The listed projects whose folders exist, which both the read and a switch's write go over, so a user server's checkbox shows the
  /// projects it changes.
  private var projectFolders: [URL] { services.workspace.projects.map(\.path).filter { FileManager.default.fileExists(atPath: $0.path) } }

  private func reload() {
    reading?.cancel()
    let projects = projectFolders
    let transcripts = services.workspace.projectsDirectory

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

    for project in services.workspace.projects {
      guard let live = project.sessions.lazy.compactMap(\.live).first(where: { $0.isRunning && $0.initializeInfo != nil }) else { continue }

      do {
        reports[project.path.path] = try await live.engine.mcpStatus()
      } catch {
        log.error("Could not read the MCP servers of \(project.path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }

    return reports
  }

  /// Lists the items the filter bar and the search field leave, the field matching name, detail, note or project, in the header's
  /// order.
  private func relist() {
    showScopes()
    let category = filterBar?.value("category") ?? ""
    var scope = ClaudeConfig.Scope(rawValue: filterBar?.value("scope") ?? "")

    // Levels gives every settings file a column, so the settings-file pop-up rests there.
    if section == .permissions, let filterBar {
      let levels = filterBar.value("layout") == "levels"
      table.showColumns(PaneTable.permissionColumnIds(levels: levels, showsManaged: rows.contains { $0.comes(from: .managed) }))
      filterBar.setEnabled("scope", !levels)

      if levels { scope = nil }
    }

    let picked = rows.filter { row in (category.isEmpty || row.category == category) && (scope.map { row.comes(from: $0) } ?? true) }
    let found = query.isEmpty ? picked : picked.filter { [$0.name, $0.detail, $0.note, $0.projectName].contains { $0.localizedStandardContains(query) } }
    table.show(ConfigRow.sorted(found, by: table.order))

    if isViewLoaded { detail.show(table.selected) }
  }

  /// Offers Managed and claude.ai in the settings-file pop-up while a row comes from there, and names the picked scope's file.
  private func showScopes() {
    guard let filterBar, !section.scopes.isEmpty else { return }

    filterBar.setOptions("scope", section.scopeOptions(adding: Set(rows.flatMap { $0.permission.map { Array($0.levels.keys) } ?? $0.scope.map { [$0] } ?? [] })))
    filterBar.setTip("scope", section.scopeFile(ClaudeConfig.Scope(rawValue: filterBar.value("scope"))))
  }

  /// Enable or Disable for an item with a switch, then Show in Viewer, for an item of one project, and Reveal in Finder, acting on the
  /// row clicked.
  private func menuItems(_ row: ConfigRow) -> [NSMenuItem] {
    let show = NSMenuItem(title: String(localized: .transcriptShowInViewer), action: row.project == nil || row.file == nil ? nil : #selector(showInViewer(_:)), keyEquivalent: "")
    let reveal = NSMenuItem(title: String(localized: .changesReveal), action: row.file == nil ? nil : #selector(revealInFinder(_:)), keyEquivalent: "")
    var items = [show, reveal]

    if let state = row.switchState {
      let toggle = NSMenuItem(title: String(localized: state.value == .on ? .projectsConfigDisable : .projectsConfigEnable), action: state.isLocked ? nil : #selector(toggleClicked(_:)), keyEquivalent: "")
      items = [toggle, .separator()] + items
    }

    for item in items {
      item.target = self
      item.representedObject = row
    }

    return items
  }

  @objc private func toggleClicked(_ sender: NSMenuItem) {
    if let row = sender.representedObject as? ConfigRow { toggle(row) }
  }

  /// Turns the plugin or server on, or off when it is on everywhere, then reads the rows again. Writes to one file run one at a time,
  /// each reading the file as it starts. A failed write leaves the checkbox as it was and says why.
  private func toggle(_ row: ConfigRow) {
    guard let state = row.switchState, !state.isLocked else { return }

    let on = state.value != .on
    let projects = projectFolders
    let plugin = row.plugin
    let server = row.server

    Task { [weak self] in
      do {
        try await Task.detached {
          if let plugin { try await ClaudeConfig.setPlugin(plugin, on: on, config: ClaudePaths.configDirectory) }

          if let server { try await ClaudeConfig.setServer(server, on: on, state: ClaudePaths.globalConfig, projects: projects) }
        }.value
      } catch {
        showError(error, as: String(localized: on ? .projectsConfigEnableFailed(name: row.name) : .projectsConfigDisableFailed(name: row.name)), on: self?.view.window)
      }

      self?.table.refreshCells()
      self?.reload()
    }
  }

  @objc private func showInViewer(_ sender: NSMenuItem) {
    if let row = sender.representedObject as? ConfigRow { open(row) }
  }

  @objc private func revealInFinder(_ sender: NSMenuItem) {
    if let row = sender.representedObject as? ConfigRow { reveal(row) }
  }

  /// Shows the file in its project's Viewer; an item every project shares shows in Finder.
  private func open(_ row: ConfigRow) {
    guard let file = row.file else { return }
    guard let project = row.project else { return reveal(row) }

    services.windows.showProject(at: project).current?.showInViewer(.file(file))
  }

  private func reveal(_ row: ConfigRow) {
    guard let file = row.file else { return }

    NSWorkspace.shared.activateFileViewerSelecting([file])
  }
}
