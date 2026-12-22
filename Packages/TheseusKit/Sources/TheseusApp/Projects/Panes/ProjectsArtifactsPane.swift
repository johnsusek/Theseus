import AppKit
import TheseusCore
import TheseusStorage
import TheseusUI

/// The Artifacts row's pane: every project's artifacts and the library's in a table, over the selected one's page. A native artifact
/// of the library or an open project has an On checkbox and a state, and an app moves to the Trash from its context menu.
final class ProjectsArtifactsPane: NSSplitViewController, SectionPane {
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
    table = PaneTable.artifacts(order: order, updated: { listing.updated[$0.key] }, native: { listing.natives[$0.key] })
    page = ArtifactPage(services: services)
    super.init(nibName: nil, bundle: nil)
    stack(table, over: page, autosaveName: "ProjectsArtifacts")
    table.onSelect = { [unowned self] in page.show(table.selected) }
    table.onOpen = { [unowned self] in open($0) }
    table.onSort = { [unowned self] in sort() }
    table.menuItems = { [unowned self] in menuItems($0) }
    table.onToggle = { [unowned self] in toggle($0) }
    page.onOpen = { [unowned self] in open($0) }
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
      _ = pane.listing.natives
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

  var badge: Int? { listing.all.isEmpty ? nil : listing.all.count }

  var rowTable: RowSelecting { table }

  var subtitle: String { listing.all.count == 1 ? String(localized: .projectsArtifactsCountOne) : String(localized: .projectsArtifactsCountMany(count: listing.all.count)) }

  func find(_ text: String) {
    guard text != query else { return }

    query = text

    if isViewLoaded { relist() }
  }

  /// Lists the artifacts the query keeps in the order; the page follows the selected one, which may have changed.
  private func relist() {
    table.show(artifactRows(listing.all, matching: query, order: order, updated: listing.updated))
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
    let native = listing.natives[listed.key]
    let open = NSMenuItem(title: String(localized: .projectsArtifactsOpen), action: #selector(openItem(_:)), keyEquivalent: "")
    let reveal = NSMenuItem(title: String(localized: .changesReveal), action: #selector(revealItem(_:)), keyEquivalent: "")
    let trash = NSMenuItem(title: String(localized: .filesMoveToTrash), action: native?.isApp == true ? #selector(trashItem(_:)) : nil, keyEquivalent: "")
    var items = [open, .separator(), reveal, trash]

    if let native {
      let toggle = NSMenuItem(title: String(localized: native.isOn ? .projectsConfigDisable : .projectsConfigEnable), action: native.state == .unapproved ? nil : #selector(toggleItem(_:)), keyEquivalent: "")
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

  /// Turns a native artifact on or off, as its checkbox does; one waiting for approval is opened from its tab or list instead.
  private func toggle(_ listed: ListedArtifact) {
    guard let native = listing.natives[listed.key], native.state != .unapproved else { return }

    services.artifacts.trust.setEnabled(!native.isOn, native.folder, window: view.window)
  }

  /// Quits the app and moves its bundle and library entry to the Trash together.
  @objc private func trashItem(_ sender: NSMenuItem) {
    guard let listed = sender.representedObject as? ListedArtifact, let native = listing.natives[listed.key], native.isApp else { return }

    Task { [weak self, services] in
      do {
        try await services.appHost.trash(native.folder)
      } catch {
        showError(error, as: String(localized: .appTrashFailed(name: native.name)), on: self?.view.window)
      }
    }
  }

  @objc private func openItem(_ sender: NSMenuItem) {
    if let listed = sender.representedObject as? ListedArtifact { open(listed) }
  }

  @objc private func revealItem(_ sender: NSMenuItem) {
    if let listed = sender.representedObject as? ListedArtifact { NSWorkspace.shared.activateFileViewerSelecting([listed.folder]) }
  }

  /// Opens the artifact as a project window's Artifacts list does: its project's window lists it and shows it in the Viewer. One in the
  /// library opens in the front project window, else in the latest project's.
  private func open(_ listed: ListedArtifact) {
    let front = NSApp.orderedWindows.lazy.compactMap { window in self.services.windows.all.first { $0.window === window } }.first?.project
    guard let project = listed.projectPath ?? front ?? services.windows.recentProjects.first?.path else { return NSSound.beep() }

    services.windows.showProject(at: project).revealArtifact(listed.folder)
  }
}
