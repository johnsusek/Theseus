import AppKit
import TheseusCore
import TheseusUI

/// A bookmark as the Bookmarks pane lists it, with where its thing is now and whether it is gone.
struct ProjectsBookmark {
  let link: ItemLink
  let path: String?
  let title: String
  let isMissing: Bool

  var projectName: String { URL(filePath: link.project).lastPathComponent }
  /// A file-backed thing's path, or a page's address.
  var location: String {
    if link.isFileBacked { return path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "" }

    return link.kind == .page ? link.key : ""
  }
}

/// The Bookmarks row's pane: every bookmark in the Bookmarks menu's order, opened as the menu opens them.
final class ProjectsBookmarksPane: NSViewController, ProjectsPane {
  private let services: AppServices
  private let table: PaneTable<ProjectsBookmark>
  private var query = ""

  init(services: AppServices) {
    self.services = services
    let columns: [PaneColumn<ProjectsBookmark>] = [
      .name("name", String(localized: .projectsColumnName), width: 220, fills: false, isDimmed: \.isMissing, tip: { $0.path ?? $0.link.key }) { bookmark in
        (bookmark.title, Mark(symbol: bookmark.isMissing ? "exclamationmark.triangle" : bookmark.link.symbol, label: bookmark.isMissing ? String(localized: .bookmarkMissing(name: bookmark.title)) : nil))
      },
      .text("project", String(localized: .projectsColumnProject), width: 140, tip: { ($0.link.project as NSString).abbreviatingWithTildeInPath }) { $0.projectName },
      .text("location", String(localized: .projectsConfigColumnPath), width: 300, fills: true, tip: { $0.location.isEmpty ? nil : $0.location }) { $0.location }
    ]
    table = PaneTable(columns, autosaveName: "ProjectsBookmarks", label: String(localized: .projectsSectionBookmarks), empty: String(localized: .bookmarksEmpty), id: { $0.link.id }, typeSelect: \.title)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsBookmarksPane is built in code") }

  override func loadView() {
    view = NSView()
    addChild(table)
    table.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(table.view)
    NSLayoutConstraint.activate([
      table.view.topAnchor.constraint(equalTo: view.topAnchor),
      table.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      table.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      table.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    ])
    table.onOpen = { [unowned self] in services.open($0.link, path: $0.path) }
    table.menuItems = { [unowned self] in menuItems($0) }

    keepCurrent(self) { pane in
      let rows = pane.rows
      Task { @MainActor [weak pane] in pane?.table.show(rows) }
    }
  }

  /// Locating finds bookmarked files moved while the pane was hidden, which no observation reports.
  func didShow() {
    if isViewLoaded { table.show(rows) }
  }

  var badge: Int? { count == 0 ? nil : count }

  var rowTable: RowSelecting { table }

  var subtitle: String { count == 1 ? String(localized: .projectsBookmarksOne) : String(localized: .projectsBookmarksMany(count: count)) }

  private var count: Int { services.bookmarkStore.bookmarks.count }

  func find(_ text: String) {
    guard text != query else { return }

    query = text

    if isViewLoaded { table.show(rows) }
  }

  /// Every bookmark whose name or project matches the toolbar field.
  private var rows: [ProjectsBookmark] {
    let bookmarks = services.bookmarkStore.locatedBookmarks().map { link, path in
      ProjectsBookmark(link: link, path: path, title: services.title(of: link, path: path), isMissing: services.isMissing(link, path: path))
    }
    guard !query.isEmpty else { return bookmarks }

    return bookmarks.filter { $0.title.localizedStandardContains(query) || $0.projectName.localizedStandardContains(query) }
  }

  // MARK: Commands

  private func menuItems(_ bookmark: ProjectsBookmark) -> [NSMenuItem] {
    var items = [item(.changesOpen, #selector(open(_:)), bookmark)]

    if bookmark.link.isFileBacked, bookmark.path != nil { items.append(item(.changesReveal, #selector(reveal(_:)), bookmark)) }

    return items + [.separator(), item(.bookmarkRemove, #selector(remove(_:)), bookmark)]
  }

  private func item(_ title: LocalizedStringResource, _ action: Selector, _ bookmark: ProjectsBookmark) -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
    item.target = self
    item.representedObject = bookmark
    return item
  }

  @objc private func open(_ sender: NSMenuItem) {
    guard let bookmark = sender.representedObject as? ProjectsBookmark else { return }

    services.open(bookmark.link, path: bookmark.path)
  }

  @objc private func reveal(_ sender: NSMenuItem) {
    guard let path = (sender.representedObject as? ProjectsBookmark)?.path else { return }

    NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
  }

  @objc private func remove(_ sender: NSMenuItem) {
    guard let bookmark = sender.representedObject as? ProjectsBookmark else { return }

    do {
      try services.bookmarkStore.removeBookmark(bookmark.link)
    } catch {
      showError(error, as: String(localized: .bookmarkFailed), on: view.window)
    }
  }
}
