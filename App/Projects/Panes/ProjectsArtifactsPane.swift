import AppKit
import TheseusCore
import TheseusUI

/// The Artifacts row's pane: every project's artifacts and the library's in a table, over the selected one's page.
final class ProjectsArtifactsPane: NSSplitViewController, ProjectsPane {
  unowned let app: AppDelegate
  private let listing: ArtifactsListing
  private let table = ArtifactsTable()
  private let page: ArtifactPage
  private var clock: Timer?

  init(app: AppDelegate) {
    self.app = app
    listing = ArtifactsListing(app: app)
    page = ArtifactPage(app: app)
    super.init(nibName: nil, bundle: nil)

    let tableItem = NSSplitViewItem(viewController: table)
    let pageItem = NSSplitViewItem(viewController: page)
    splitView.isVertical = false
    splitView.dividerStyle = .thin
    tableItem.minimumThickness = 120
    pageItem.minimumThickness = 160
    addSplitViewItem(tableItem)
    addSplitViewItem(pageItem)
    splitView.autosaveName = "ProjectsArtifacts"
    table.onSelect = { [unowned self] in page.show($0) }
    table.onOpen = { [unowned self] in open($0) }
    page.onOpen = { [unowned self] in open($0) }
    page.onAppear = { [unowned self] in catchUp() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsArtifactsPane is built in code") }

  /// Relative times move with the clock, so while the pane is on screen the dates are read again every 30 seconds.
  override func viewDidLoad() {
    super.viewDidLoad()
    keepCurrent(self) { pane in pane.table.show(pane.listing.all, updated: pane.listing.updated) }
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

  var subtitle: String { listing.all.count == 1 ? String(localized: .projectsArtifactsCountOne) : String(localized: .projectsArtifactsCountMany(count: listing.all.count)) }

  func find(_ text: String) { table.query = text }

  /// Opens the artifact as a project window's Artifacts list does: its project's window lists it and shows it in the Viewer. One in the
  /// library opens in the front project window, else in the latest project's.
  private func open(_ listed: ListedArtifact) {
    let front = NSApp.orderedWindows.lazy.compactMap { window in self.app.windows.first { $0.window === window } }.first?.project
    guard let project = listed.projectPath ?? front ?? app.recentProjects.first?.path else { return NSSound.beep() }

    app.showProject(at: project).revealArtifact(listed.folder)
  }
}
