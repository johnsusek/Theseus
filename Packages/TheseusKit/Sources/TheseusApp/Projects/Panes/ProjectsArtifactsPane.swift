import AppKit
import TheseusCore
import TheseusStorage
import TheseusUI

/// The Artifacts row's pane: every project's artifacts and the library's in a table, over the selected one's page. An applet
/// of the library or an open project has an On checkbox and a state, and a Dock applet moves to the Trash from its context menu.
final class ProjectsArtifactsPane: NSSplitViewController, ScopedPane, SearchableSection {
  private let services: AppServices
  private let listing: ArtifactsListing
  private let table: PaneTable<ListedArtifact>
  private let page: ArtifactPage
  private var order: ArtifactOrder
  /// The toolbar field's text; only artifacts whose name or project contains it list.
  private var query = ""
  private var clock: Timer?

  init(services: AppServices) {
    let listing = ArtifactsListing(services: services)
    let order: ArtifactOrder = AppSettings.shared.read(.projectsArtifactsOrder) ?? ArtifactOrder()
    self.services = services
    self.listing = listing
    self.order = order
    table = PaneTable.artifacts(order: order, updated: { listing.updated[$0.key] }, applet: { listing.applets[$0.key] })
    page = ArtifactPage(services: services)
    super.init(nibName: nil, bundle: nil)
    stack(table, over: page, autosaveName: "ProjectsArtifacts")
    table.onSelect = { [unowned self] in page.show(table.selected) }
    table.onOpen = { [services] in services.open($0) }
    table.onSort = { [unowned self] in sort() }
    table.menuItems = { [unowned self] in menuItems($0) }
    table.onToggle = { [unowned self] in toggle($0) }
    page.onOpen = { [services] in services.open($0) }
    page.onAppear = { [unowned self] in catchUp() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsArtifactsPane is built in code") }

  /// Relative times move with the clock, so while the pane is on screen the dates are read again every 30 seconds.
  override func viewDidLoad() {
    super.viewDidLoad()
    keepCurrent(self) { pane in pane.relist() }
    // The On and State columns follow the runtime.
    keepCurrent(self) { pane in
      _ = pane.listing.applets
      pane.table.refreshCells()
    }
    clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.page.isPresent else { return }

        self.catchUp()
      }
    }
  }

  private func catchUp() {
    listing.readDates()
    table.refreshCells()
  }

  var scope: String? {
    didSet {
      if scope != oldValue, isViewLoaded { relist() }
    }
  }

  var rowTable: RowSelecting { table }

  var subtitle: String {
    let count = count(in: scope) ?? 0
    return count == 1 ? String(localized: .projectsArtifactsCountOne) : String(localized: .projectsArtifactsCountMany(count: count))
  }

  /// A project's artifacts leave out the library's.
  func count(in path: String?) -> Int? { artifacts(in: path).count }

  private func artifacts(in path: String?) -> [ListedArtifact] {
    guard let path else { return listing.all }

    return listing.all.filter { $0.projectPath?.path == path }
  }

  func find(_ text: String) {
    guard text != query else { return }

    query = text

    if isViewLoaded { relist() }
  }

  func searchItems(matching query: String) -> [SearchItem] {
    artifactRows(listing.all, matching: query, order: order, updated: listing.updated).map { .artifact($0, updated: listing.updated[$0.key]) }
  }

  /// Lists the artifacts the query keeps in the order; the page follows the selected one, which may have changed.
  private func relist() {
    table.show(artifactRows(artifacts(in: scope), matching: query, order: order, updated: listing.updated))
    page.show(table.selected)
  }

  private func sort() {
    guard let descriptor = table.order, let column = descriptor.key.flatMap(ArtifactColumn.init) else { return }

    order = ArtifactOrder(column: column, ascending: descriptor.ascending)
    AppSettings.shared.write(order, .projectsArtifactsOrder)
    relist()
  }

  /// Enable or Disable for a row with a checkbox, Open, then Reveal in Finder and Move to Trash, acting on the row clicked.
  private func menuItems(_ listed: ListedArtifact) -> [NSMenuItem] {
    let applet = listing.applets[listed.key]
    let open = NSMenuItem(title: String(localized: .projectsArtifactsOpen), action: #selector(openItem(_:)), keyEquivalent: "")
    let reveal = NSMenuItem(title: String(localized: .changesReveal), action: #selector(revealItem(_:)), keyEquivalent: "")
    let trash = NSMenuItem(title: String(localized: .filesMoveToTrash), action: applet?.isDocked == true ? #selector(trashItem(_:)) : nil, keyEquivalent: "")
    var items = [open, .separator(), reveal, trash]

    if let applet {
      let toggle = NSMenuItem(title: String(localized: applet.isOn ? .projectsConfigDisable : .projectsConfigEnable), action: applet.state == .unapproved ? nil : #selector(toggleItem(_:)), keyEquivalent: "")
      items = [toggle, .separator()] + items
    }

    for item in items {
      item.target = self
      item.representedObject = listed
    }

    return items
  }

  @objc private func toggleItem(_ sender: NSMenuItem) {
    if let listed = sender.representedObject as? ListedArtifact { toggle(listed) }
  }

  /// Turns an applet on or off, as its checkbox does; one waiting for approval is opened from its tab or list instead.
  private func toggle(_ listed: ListedArtifact) {
    guard let applet = listing.applets[listed.key], applet.state != .unapproved else { return }

    services.applets.trust.setEnabled(!applet.isOn, applet.folder, window: view.window)
  }

  /// Quits the applet and moves its bundle and library entry to the Trash together.
  @objc private func trashItem(_ sender: NSMenuItem) {
    guard let listed = sender.representedObject as? ListedArtifact, let applet = listing.applets[listed.key], applet.isDocked else { return }

    Task { [weak self, services] in
      do {
        try await services.appletProcesses.trash(applet.folder)
      } catch {
        showError(error, as: String(localized: .appletTrashFailed(name: applet.name)), on: self?.view.window)
      }
    }
  }

  @objc private func openItem(_ sender: NSMenuItem) {
    if let listed = sender.representedObject as? ListedArtifact { services.open(listed) }
  }

  @objc private func revealItem(_ sender: NSMenuItem) {
    if let listed = sender.representedObject as? ListedArtifact { NSWorkspace.shared.activateFileViewerSelecting([listed.folder]) }
  }
}

extension AppServices {
  /// Opens the artifact as a project window's Artifacts list does: its project's window lists it and shows it in the Viewer. One in the
  /// library opens in the front project window, else in the latest project's.
  func open(_ listed: ListedArtifact) {
    let front = NSApp.orderedWindows.lazy.compactMap { window in self.windows.all.first { $0.window === window } }.first?.project
    guard let project = listed.projectPath ?? front ?? windows.recentProjects.first?.path else { return NSSound.beep() }

    windows.showProject(at: project).revealArtifact(listed.folder)
  }
}
