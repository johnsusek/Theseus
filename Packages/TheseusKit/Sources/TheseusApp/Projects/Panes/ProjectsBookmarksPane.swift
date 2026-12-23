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

/// The Bookmarks row's pane: every bookmark in the Bookmarks menu's order, opened as the menu opens them. A drag puts one in another
/// place while the search field is empty, and Delete removes the selected one.
final class ProjectsBookmarksPane: NSViewController, ScopedPane, SearchableSection {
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
    embed(table)
    table.onOpen = { [unowned self] in services.open($0.link, path: $0.path) }
    table.menuItems = { [unowned self] in menuItems($0) }
    table.onDelete = { [unowned self] in table.selected.map(remove) }
    allowMoves()

    keepCurrent(self) { pane in
      let rows = pane.rows(matching: pane.query, in: pane.scope)
      Task { @MainActor [weak pane] in pane?.table.show(rows) }
    }
  }

  /// Locating finds bookmarked files moved while the pane was hidden, which no observation reports.
  func didShow() {
    if isViewLoaded { table.show(rows(matching: query, in: scope)) }
  }

  var scope: String? {
    didSet {
      guard scope != oldValue, isViewLoaded else { return }

      allowMoves()
      table.show(rows(matching: query, in: scope))
    }
  }

  var rowTable: RowSelecting { table }

  var subtitle: String {
    let count = count(in: scope) ?? 0
    return count == 1 ? String(localized: .projectsBookmarksOne) : String(localized: .projectsBookmarksMany(count: count))
  }

  func count(in path: String?) -> Int? {
    let bookmarks = services.bookmarkStore.bookmarks
    guard let path else { return bookmarks.count }

    return bookmarks.filter { $0.project == path }.count
  }

  func find(_ text: String) {
    guard text != query else { return }

    query = text
    guard isViewLoaded else { return }

    allowMoves()
    table.show(rows(matching: query, in: scope))
  }

  /// A filtered list has no places to drop between, so rows drag only while the field is empty and every project's bookmarks list.
  private func allowMoves() {
    table.onMove = query.isEmpty && scope == nil ? { [unowned self] offsets, offset in move(offsets, to: offset) } : nil
  }

  private func move(_ offsets: IndexSet, to offset: Int) {
    do {
      try services.bookmarkStore.moveBookmarks(fromOffsets: offsets, toOffset: offset)
    } catch {
      showError(error, as: String(localized: .bookmarkFailed), on: view.window)
    }
  }

  func searchItems(matching query: String) -> [SearchItem] { rows(matching: query, in: nil).map(SearchItem.bookmark) }

  /// Every bookmark of the project at `project`, or of every project when nil, whose name or project matches `query`.
  private func rows(matching query: String, in project: String?) -> [ProjectsBookmark] {
    let bookmarks = services.bookmarkStore.locatedBookmarks().filter { project == nil || $0.link.project == project }.map { link, path in
      ProjectsBookmark(link: link, path: path, title: services.title(of: link, path: path), isMissing: services.isMissing(link, path: path))
    }
    guard !query.isEmpty else { return bookmarks }

    return bookmarks.filter { $0.title.localizedStandardContains(query) || $0.projectName.localizedStandardContains(query) }
  }

  // MARK: Commands

  private func menuItems(_ bookmark: ProjectsBookmark) -> [NSMenuItem] {
    var items = [item(.changesOpen, #selector(open(_:)), bookmark)]

    if bookmark.link.isFileBacked, bookmark.path != nil { items.append(item(.changesReveal, #selector(reveal(_:)), bookmark)) }

    return items + [.separator(), item(.bookmarkRemove, #selector(removeItem(_:)), bookmark)]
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

  @objc private func removeItem(_ sender: NSMenuItem) {
    if let bookmark = sender.representedObject as? ProjectsBookmark { remove(bookmark) }
  }

  private func remove(_ bookmark: ProjectsBookmark) {
    do {
      try services.bookmarkStore.removeBookmark(bookmark.link)
    } catch {
      showError(error, as: String(localized: .bookmarkFailed), on: view.window)
    }
  }
}
