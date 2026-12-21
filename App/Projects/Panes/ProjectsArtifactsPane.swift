import AppKit
import TheseusCore
import TheseusStorage
import TheseusUI

/// The Artifacts row's pane: every project's artifacts and the library's in a table, over the selected one's page.
final class ProjectsArtifactsPane: NSSplitViewController, ProjectsPane {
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
    table = PaneTable.artifacts(order: order) { listing.updated[$0.key] }
    page = ArtifactPage(services: services)
    super.init(nibName: nil, bundle: nil)
    stack(table, over: page, autosaveName: "ProjectsArtifacts")
    table.onSelect = { [unowned self] in page.show(table.selected) }
    table.onOpen = { [unowned self] in open($0) }
    table.onSort = { [unowned self] in sort() }
    table.menuItems = { [unowned self] in menuItems($0) }
    page.onOpen = { [unowned self] in open($0) }
    page.onAppear = { [unowned self] in catchUp() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsArtifactsPane is built in code") }

  /// Relative times move with the clock, so while the pane is on screen the dates are read again every 30 seconds.
  override func viewDidLoad() {
    super.viewDidLoad()
    keepCurrent(self) { pane in pane.relist() }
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

  /// Open, then Reveal in Finder, acting on the row clicked.
  private func menuItems(_ listed: ListedArtifact) -> [NSMenuItem] {
    let open = NSMenuItem(title: String(localized: .projectsArtifactsOpen), action: #selector(openItem(_:)), keyEquivalent: "")
    let reveal = NSMenuItem(title: String(localized: .changesReveal), action: #selector(revealItem(_:)), keyEquivalent: "")

    for item in [open, reveal] {
      item.target = self
      item.representedObject = listed
    }

    return [open, .separator(), reveal]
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
