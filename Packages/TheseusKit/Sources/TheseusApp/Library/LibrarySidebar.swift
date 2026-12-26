import AppKit
import TheseusCore
import TheseusUI

/// A project window's Library list: the folders in the project with an `artifact.json` or `applet.json`, and the applet library's applets, artifacts
/// under Artifacts and applets under Applets, narrowed by the filter text, the bookmarked ones first under Bookmarks. It draws as icons
/// or rows, as the window's choice says, and a double click or Return shows one in the Viewer. The rows' selection is the list's in
/// both, so the grid's follows it.
final class LibrarySidebar: SidebarListController<Library.Item>, SidebarList, LinkSource {
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("libraryItem")
  var onSelect: (Library.Item) -> Void = { _ in }
  /// The applets in the applet library, which every project lists; reading them follows their changes.
  var appletLibrary: () -> [Library.Item] = { [] }
  private let discovery: ProjectFiles
  private var project: URL { discovery.project }
  /// Nil until the first search finishes.
  private var all: [Library.Item]?
  private var appletLibraryItems: [Library.Item] = []
  /// The window's state, whose sidebar choices hold the list's style.
  private unowned let window: ProjectWindowState
  private let grid = LibraryGrid()
  private lazy var stylePicker: NSSegmentedControl = {
    let titles = [String(localized: .libraryViewIcons), String(localized: .libraryViewList)]
    let images = zip(["square.grid.2x2", "list.bullet"], titles).map { NSImage(systemSymbolName: $0, accessibilityDescription: $1) ?? NSImage() }
    let picker = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(pickStyle(_:)))
    picker.controlSize = .large

    for (index, title) in titles.enumerated() { picker.setToolTip(title, forSegment: index) }

    picker.selectedSegment = window.libraryStyle.rawValue
    return picker
  }()

  init(discovery: ProjectFiles, window: ProjectWindowState, bookmarks: BookmarkStore) {
    self.discovery = discovery
    self.window = window
    super.init(label: String(localized: .sidebarLibrary), empty: String(localized: .libraryEmpty), opensOn: [.doubleClick, .returnKey], bookmarks: bookmarks, id: \.folder.path)
    grid.onOpen = { [unowned self] in onSelect($0) }
    grid.onSelect = { [unowned self] item in
      guard let item else { return outline.deselectAll(nil) }

      select(item.folder.path, waits: false)
    }
    grid.menuItems = { [unowned self] in menuItems(for: $0) }
    grid.isOpen = { [unowned self] in isHeaderOpen($0) }
    grid.onToggle = { [unowned self] in setHeader($0, open: $1) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("LibrarySidebar is built in code") }

  override var linkProject: URL? { project }

  var selectedFolder: URL? { selectedRows.first?.folder }

  /// The grid sits where the rows do, and one of the two shows.
  override func loadView() {
    super.loadView()
    guard let rows = outline.enclosingScrollView else { return }

    grid.scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(grid.scroll, positioned: .below, relativeTo: rows)
    NSLayoutConstraint.activate([
      grid.scroll.topAnchor.constraint(equalTo: rows.topAnchor),
      grid.scroll.bottomAnchor.constraint(equalTo: rows.bottomAnchor),
      grid.scroll.leadingAnchor.constraint(equalTo: rows.leadingAnchor),
      grid.scroll.trailingAnchor.constraint(equalTo: rows.trailingAnchor)
    ])
    keepCurrent(self) { $0.showStyle() }
  }

  private func showStyle() {
    let icons = window.libraryStyle == .icons
    stylePicker.selectedSegment = window.libraryStyle.rawValue
    grid.scroll.isHidden = !icons
    outline.enclosingScrollView?.isHidden = icons

    // A header closed or opened in the rows shows so in the icons.
    if icons { grid.reload(selected: selectedFolder) }
  }

  @objc private func pickStyle(_ sender: NSSegmentedControl) {
    guard let style = LibraryStyle(rawValue: sender.selectedSegment) else { return }

    window.libraryStyle = style
    showStyle()
    focus()
  }

  override func focus() { view.window?.makeFirstResponder(window.libraryStyle == .icons ? grid.collection : outline) }

  /// The project window the list belongs to, also while it shows in a window of its own.
  private var host: ProjectWindowController? {
    let controller = view.window?.windowController

    return controller as? ProjectWindowController ?? (controller as? SidebarListWindow)?.followed
  }

  override func menuItems(for item: Library.Item) -> [NSMenuItem] {
    let open = NSMenuItem(title: String(localized: .libraryMenuOpen), action: #selector(openLibraryItem(_:)), keyEquivalent: "")
    open.target = self
    open.representedObject = item
    let title = host?.files?.holds(item.folder) == true ? String(localized: .libraryMenuShowFolder) : String(localized: .changesReveal)
    let show = NSMenuItem(title: title, action: #selector(showFolder(_:)), keyEquivalent: "")
    show.target = self
    show.representedObject = item.folder
    let trash = NSMenuItem(title: String(localized: .filesMoveToTrash), action: #selector(moveFilesToTrash(_:)), keyEquivalent: "")
    trash.target = self
    trash.representedObject = item
    trash.showMenuBarShortcut()
    let commands = host?.viewer.libraryCommands.menuItems(folder: item.folder) ?? []
    return [open, .separator()] + linkItems(for: item) + [.separator(), show] + commands + [.separator(), trash]
  }

  @objc private func openLibraryItem(_ sender: NSMenuItem) {
    guard let item = sender.representedObject as? Library.Item else { return }

    onSelect(item)
  }

  /// The clicked item from its context menu, else the selected one for the menu bar's Move to Trash.
  @objc func moveFilesToTrash(_ sender: Any?) {
    let item = (sender as? NSMenuItem)?.representedObject as? Library.Item ?? selectedRows.first
    guard let item, let host else { return }

    Task { [weak self, services = host.services] in
      do {
        try await services.trashLibraryItem(item.folder)
      } catch {
        showError(error, as: String(localized: .appletTrashFailed(name: item.manifest.name)), on: self?.view.window)
      }
    }
  }

  @objc private func showFolder(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }

    if let host, host.files?.holds(folder) == true {
      host.revealInSidebar(folder)
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
  }

  var barContent: FilterBarContent? { FilterBarContent(accessory: stylePicker) }


  func activate(_ activation: SidebarActivation) {
    keepCurrent(activation) { [weak self] _ in
      guard let self else { return }

      let found = discovery.libraryItems
      let foundLibrary = appletLibrary()
      guard all != found || appletLibraryItems != foundLibrary else { return }

      all = found
      appletLibraryItems = foundLibrary
      showsEmpty = found?.isEmpty == true && foundLibrary.isEmpty
      relist()
    }
    followLinks(activation)
  }

  /// Selects the item in `folder`, now or once the search finds it.
  func select(_ folder: String) {
    select(folder, waits: true)
    grid.select(selectedFolder)
  }

  /// Keeps the selected item in view, and the grid showing what the rows do.
  override func relist(animated: Bool = false) {
    super.relist(animated: animated)

    if outline.selectedRow >= 0 { outline.scrollRowToVisible(outline.selectedRow) }

    grid.show(bookmarking(sections()), selected: selectedFolder)
  }

  /// The project's and the applet library's items the filter text matches, artifacts under Artifacts, then applets under Applets.
  override func sections() -> [Section] {
    let found = libraryItems((all ?? []) + appletLibraryItems, matching: query)
    return [Section(String(localized: .sidebarArtifacts), rows: found.filter { !$0.isApplet }), Section(String(localized: .sidebarApplets), rows: found.filter(\.isApplet))]
  }

  override func lines(of item: Library.Item) -> Int { 2 }

  override func typeSelectTitle(of item: Library.Item) -> String? { item.manifest.name }

  /// The applet's icon or a page's document icon, then the name over the folder as the Files sidebar shows it: from the project, or
  /// under an added folder's name.
  override func cell(for item: Library.Item, shown: NSView?) -> NSView? {
    let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.cellIdentifier, followsRowSize: true)
    let folder = item.folder.path
    var place = (folder as NSString).abbreviatingWithTildeInPath

    if folder == project.path {
      place = "."
    } else if folder.hasPrefix(project.path + "/") {
      place = String(folder.dropFirst(project.path.count + 1))
    } else if let added = discovery.folders.first(where: { folder == $0.path || folder.hasPrefix($0.path + "/") }) {
      place = added.lastPathComponent + folder.dropFirst(added.path.count)
    }

    cell.iconWidth = 36
    cell.show(icon: item.icon(points: 36))

    cell.show(title: item.manifest.name, subtitle: place)
    cell.subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    cell.subtitle.lineBreakMode = .byTruncatingMiddle
    cell.toolTip = folder
    return cell
  }

  override func open(_ item: Library.Item) { onSelect(item) }
}

extension Library.Item: SidebarRow {
  var linkKind: ItemLink.Kind? { .libraryItem }
  var linkKey: String { folder.standardizedFileURL.path }
  var linkTitle: String { manifest.name }
}
