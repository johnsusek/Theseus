import AppKit
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

/// The pane of Skills, Agents, Memories, Instructions, Plugins, MCP Servers, Hooks or Permissions: a table of the section's items at user scope and in every project,
/// or of everything that loads in the picked project, over the selected item's file, read-only but for the switches of plugins and MCP servers. It reads them again when it shows
/// and when its window comes forward. An MCP server's status and tools come from a conversation running in its project.
@Observable
final class ConfigPane: NSSplitViewController, SectionPane,SearchableSection {
  @ObservationIgnored private let services: AppServices
  let section: ProjectsSection
  /// Every item, before the picked project and the filter bar narrow them.
  private var rows: [ConfigRow] = []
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
    table.file = { section.rowsAreFiles ? $0.file : nil }
    table.symbol = section.symbol
    table.onSort = { [unowned self] in relist() }
    table.menuItems = { [unowned self] in menuItems($0) }

    if section == .plugins || section == .mcpServers { table.onToggle = { [unowned self] in toggle($0) } }

    NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    // Sets the layout's columns before the first read, which lists nothing when the section is empty.
    relist()
    reload()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ConfigPane is built in code") }

  isolated deinit {
    reading?.cancel()
  }

  func didShow() { reload() }

  @ObservationIgnored var scope: String? {
    didSet {
      if scope != oldValue { relist() }
    }
  }

  func count(in path: String?) -> Int? { rows.filter { $0.loads(in: path) }.count }

  var rowTable: RowSelecting { table }

  var subtitle: String { section.count(count(in: scope) ?? 0) }

  func searchItems(matching query: String) -> [SearchItem] {
    rows.filter { row in [row.name, row.detail, row.note, row.projectName].contains { $0.localizedStandardContains(query) } }.map { .config(section, $0) }
  }

  @objc private func windowBecameKey(_ notification: Notification) {
    guard let window = viewIfLoaded?.window, notification.object as? NSWindow === window else { return }

    reload()
  }

  /// The listed projects whose folders exist, which both the read and a switch's write go over, so a user server's checkbox shows the
  /// projects it changes.
  private var projectFolders: [URL] { services.workspace.projects.map(\.path).filter(listsProjectFolder) }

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

  /// Lists the items the picked project and the filter bar leave, in the header's order.
  private func relist() {
    showScopes()
    let category = filterBar?.value("category") ?? ""
    var file = ClaudeConfig.Scope(rawValue: filterBar?.value("scope") ?? "")

    // Levels gives every settings file a column, so the settings-file segments rest there.
    if section == .permissions, let filterBar {
      let levels = filterBar.value("layout") == "levels"
      table.showColumns(PaneTable.permissionColumnIds(levels: levels, showsManaged: rows.contains { $0.comes(from: .managed) }))
      filterBar.setEnabled("scope", !levels)

      if levels { file = nil }
    }

    let picked = rows.filter { row in row.loads(in: scope) && (category.isEmpty || row.category == category) && (file.map { row.comes(from: $0) } ?? true) }
    table.show(ConfigRow.sorted(picked, by: table.order))

    if isViewLoaded { detail.show(table.selected) }
  }

  /// Offers Managed and claude.ai in the settings-file segments while a row comes from there, and names the picked scope's file.
  private func showScopes() {
    guard let filterBar, !section.scopes.isEmpty else { return }

    filterBar.setOptions("scope", section.scopeOptions(adding: Set(rows.flatMap { $0.permission.map { Array($0.levels.keys) } ?? $0.scope.map { [$0] } ?? [] })))
    filterBar.setTip("scope", section.scopeFile(ClaudeConfig.Scope(rawValue: filterBar.value("scope"))))
  }

  /// Enable or Disable for an item with a switch, then Show in Viewer, for an item of one project, and Reveal in Finder, acting on the
  /// row clicked.
  private func menuItems(_ row: ConfigRow) -> [NSMenuItem] {
    let show = NSMenuItem(title: String(localized: .Shared.transcriptShowInViewer), action: row.project == nil || row.file == nil ? nil : #selector(showInViewer(_:)), keyEquivalent: "")
    let reveal = NSMenuItem(title: String(localized: .changesReveal), action: row.file == nil ? nil : #selector(revealInFinder(_:)), keyEquivalent: "")
    var items = row.file.map(canReveal) == false ? [show] : [show, reveal]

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
