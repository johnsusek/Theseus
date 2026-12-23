import AppKit
import TheseusCore

/// The Triggers row's pane: every project's triggers over the conversation the selected one started last, read only.
final class ProjectsTriggersPane: NSSplitViewController, ScopedPane, SearchableSection {
  private let services: AppServices
  private let table = PaneTable.triggers()
  private let detail: TriggerDetail
  private var query = ""
  private var clock: Timer?

  init(services: AppServices) {
    self.services = services
    detail = TriggerDetail(services: services)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsTriggersPane is built in code") }

  override func viewDidLoad() {
    super.viewDidLoad()
    stack(table, over: detail, autosaveName: "ProjectsTriggersConversation")
    table.onSelect = { [unowned self] in showDetail() }
    table.onOpen = { [unowned self] in open($0) }
    table.menuItems = { [unowned self] in menuItems($0) }

    // The rows show outside this observation, which follows only what they list, not the conversation under them.
    keepCurrent(self) { pane in
      let rows = pane.rows(matching: pane.query, in: pane.scope)
      Task { @MainActor [weak pane] in pane?.show(rows) }
    }
  }

  /// Next and last runs read relative to now, so the cells refresh every 30 seconds while the window is open. The conversation
  /// follows only then too.
  override func viewDidAppear() {
    super.viewDidAppear()
    showDetail()
    clock?.invalidate()
    clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.table.refreshCells() }
    }
  }

  override func viewDidDisappear() {
    super.viewDidDisappear()
    clock?.invalidate()
    clock = nil
    showDetail()
  }

  var scope: String? {
    didSet {
      if scope != oldValue, isViewLoaded { show(rows(matching: query, in: scope)) }
    }
  }

  var rowTable: RowSelecting { table }

  var subtitle: String {
    let count = count(in: scope) ?? 0
    return count == 1 ? String(localized: .projectsTriggersOne) : String(localized: .projectsTriggersMany(count: count))
  }

  /// Trigger files as the project's window or the search last found them.
  func count(in path: String?) -> Int? {
    services.workspace.projects.filter { path == nil || $0.path.path == path }.reduce(0) { $0 + (services.files(in: $1.path).triggers?.count ?? 0) }
  }

  func find(_ text: String) {
    guard text != query else { return }

    query = text

    if isViewLoaded { show(rows(matching: query, in: scope)) }
  }

  func searchItems(matching query: String) -> [SearchItem] { rows(matching: query, in: nil).map(SearchItem.trigger) }

  /// The triggers of the project at `project`, or of every project by name when nil, whose name or project matches `query`.
  private func rows(matching query: String, in project: String?) -> [ProjectsTrigger] {
    let agentOn = services.triggers.agentStatus == .enabled
    let projects = services.workspace.projects.filter { project == nil || $0.path.path == project }.sorted { first, second in
      let order = first.name.localizedStandardCompare(second.name)
      return order == .orderedSame ? first.path.path < second.path.path : order == .orderedAscending
    }
    var seen: Set<String> = []
    let triggers = projects.flatMap { project in
      services.triggers.items(in: services.files(in: project.path)).filter { seen.insert($0.path).inserted }.map { ProjectsTrigger(project: project.path, projectName: project.name, item: $0, agentOn: agentOn) }
    }
    guard !query.isEmpty else { return triggers }

    return triggers.filter { $0.item.name.localizedStandardContains(query) || $0.projectName.localizedStandardContains(query) }
  }

  private func show(_ rows: [ProjectsTrigger]) {
    table.show(rows)
    showDetail()
  }

  /// The selected trigger's latest conversation, followed only while the window is open.
  private func showDetail() {
    let trigger = table.selected
    let session = view.window?.isVisible == true ? trigger?.latestSession.flatMap(services.workspace.session) : nil
    detail.show(session, empty: String(localized: trigger == nil ? .projectsTriggersNoSelection : .projectsTriggersNoConversation))
  }

  /// A double-click or Return opens the conversation the trigger started last, in its project's window.
  private func open(_ trigger: ProjectsTrigger) {
    guard let session = trigger.latestSession.flatMap(services.workspace.session) else { return NSSound.beep() }

    services.windows.showConversation(session)
  }

  // MARK: Commands

  /// Approve or Revoke, Pause or Resume and Run Now, then Open Conversation, Show File and Reveal in Finder, and the switch that
  /// pauses every trigger, as the project's Triggers list has them.
  private func menuItems(_ trigger: ProjectsTrigger) -> [NSMenuItem] {
    let state = trigger.item.state
    var items = [state.canRun ? item(.triggerMenuRevoke, #selector(revoke(_:)), trigger) : item(.triggerMenuApprove, #selector(approve(_:)), trigger)]

    if state.canRun {
      items.append(item(state == .paused ? .triggerMenuResume : .triggerMenuPause, #selector(togglePaused(_:)), trigger))
      items.append(item(.triggerMenuRunNow, #selector(runNow(_:)), trigger))
    }

    items.append(.separator())

    if trigger.latestSession != nil { items.append(item(.projectsTriggersOpenConversation, #selector(openLatest(_:)), trigger)) }

    items += [item(.triggerMenuShowFile, #selector(showFile(_:)), trigger), item(.changesReveal, #selector(revealFile(_:)), trigger), .separator()]
    items.append(NSMenuItem(title: String(localized: .menuProjectPauseAllTriggers), action: #selector(AppActions.togglePauseAllTriggers(_:)), keyEquivalent: ""))
    return items
  }

  private func item(_ title: LocalizedStringResource, _ action: Selector, _ trigger: ProjectsTrigger) -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
    item.target = self
    item.representedObject = trigger
    return item
  }

  private func trigger(_ sender: NSMenuItem) -> ProjectsTrigger? { sender.representedObject as? ProjectsTrigger }

  /// Asks in the project's window, which shows the file's Triggers list behind the sheet.
  @objc private func approve(_ sender: NSMenuItem) {
    guard let trigger = trigger(sender) else { return }

    services.windows.showProject(at: trigger.project).triggerApproval.approveTrigger(at: trigger.item.path)
  }

  @objc private func revoke(_ sender: NSMenuItem) {
    if let trigger = trigger(sender) { services.triggers.revoke(trigger.item.path) }
  }

  @objc private func togglePaused(_ sender: NSMenuItem) {
    if let trigger = trigger(sender) { services.triggers.togglePaused(trigger.item.path) }
  }

  @objc private func runNow(_ sender: NSMenuItem) {
    if let trigger = trigger(sender) { services.triggers.runNow(trigger.item.path) }
  }

  @objc private func openLatest(_ sender: NSMenuItem) {
    if let trigger = trigger(sender) { open(trigger) }
  }

  /// The file in the Viewer of the project's window, with the trigger selected in its Triggers list.
  @objc private func showFile(_ sender: NSMenuItem) {
    guard let trigger = trigger(sender) else { return }

    services.windows.showProject(at: trigger.project).revealTrigger(trigger.item.path)
  }

  @objc private func revealFile(_ sender: NSMenuItem) {
    if let trigger = trigger(sender) { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: trigger.item.path)]) }
  }
}
