import AppKit
import TheseusCore
import TheseusUI

/// A project window's Library list: the folders in the project with an `artifact.json` or `applet.json`, and the library's applets, pages
/// under Pages and applets under Applets, narrowed by the filter text, the bookmarked ones first under Bookmarks. It draws as icons
/// or rows, as the window's choice says, and a double click or Return shows one in the Viewer. The rows' selection is the list's in
/// both, so the grid's follows it.
final class ArtifactsSidebar: SidebarListController<LocalArtifact>, SidebarList, LinkSource {
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("artifact")
  var onSelect: (LocalArtifact) -> Void = { _ in }
  /// The artifacts in the library, which every project lists; reading them follows the artifacts' changes.
  var library: () -> [LocalArtifact] = { [] }
  private let discovery: ProjectFiles
  private var project: URL { discovery.project }
  /// Nil until the first search finishes.
  private var all: [LocalArtifact]?
  private var libraryArtifacts: [LocalArtifact] = []
  /// The window's state, whose sidebar choices hold the list's style.
  private unowned let window: ProjectWindowState
  private let grid = ArtifactsGrid()
  private lazy var stylePicker: NSSegmentedControl = {
    let titles = [String(localized: .artifactsViewIcons), String(localized: .artifactsViewList)]
    let images = zip(["square.grid.2x2", "list.bullet"], titles).map { NSImage(systemSymbolName: $0, accessibilityDescription: $1) ?? NSImage() }
    let picker = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(pickStyle(_:)))
    picker.controlSize = .large

    for (index, title) in titles.enumerated() { picker.setToolTip(title, forSegment: index) }

    picker.selectedSegment = window.artifactStyle.rawValue
    return picker
  }()

  init(discovery: ProjectFiles, window: ProjectWindowState, bookmarks: BookmarkStore) {
    self.discovery = discovery
    self.window = window
    super.init(label: String(localized: .sidebarLibrary), empty: String(localized: .artifactsEmpty), headers: .flat, opensOn: [.doubleClick, .returnKey], bookmarks: bookmarks, id: \.folder.path)
    grid.onOpen = { [unowned self] in onSelect($0) }
    grid.onSelect = { [unowned self] artifact in
      guard let artifact else { return outline.deselectAll(nil) }

      select(artifact.folder.path, waits: false)
    }
    grid.menuItems = { [unowned self] in menuItems(for: $0) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactsSidebar is built in code") }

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
    let icons = window.artifactStyle == .icons
    stylePicker.selectedSegment = window.artifactStyle.rawValue
    grid.scroll.isHidden = !icons
    outline.enclosingScrollView?.isHidden = icons

    if icons { grid.select(selectedFolder) }
  }

  @objc private func pickStyle(_ sender: NSSegmentedControl) {
    guard let style = ArtifactStyle(rawValue: sender.selectedSegment) else { return }

    window.artifactStyle = style
    showStyle()
    focus()
  }

  override func focus() { view.window?.makeFirstResponder(window.artifactStyle == .icons ? grid.collection : outline) }

  /// The project window the list belongs to, also while it shows in the sidebar window.
  private var host: ProjectWindowController? {
    let controller = view.window?.windowController

    return controller as? ProjectWindowController ?? (controller as? SidebarWindow)?.followed
  }

  override func menuItems(for artifact: LocalArtifact) -> [NSMenuItem] {
    let open = NSMenuItem(title: String(localized: .artifactMenuOpen), action: #selector(openArtifact(_:)), keyEquivalent: "")
    open.target = self
    open.representedObject = artifact
    let title = host?.files?.holds(artifact.folder) == true ? String(localized: .artifactMenuShowFolder) : String(localized: .changesReveal)
    let show = NSMenuItem(title: title, action: #selector(showFolder(_:)), keyEquivalent: "")
    show.target = self
    show.representedObject = artifact.folder
    let trash = NSMenuItem(title: String(localized: .filesMoveToTrash), action: #selector(moveFilesToTrash(_:)), keyEquivalent: "")
    trash.target = self
    trash.representedObject = artifact
    trash.showMenuBarShortcut()
    let commands = host?.viewer.artifactCommands.menuItems(folder: artifact.folder) ?? []
    return [open, .separator()] + linkItems(for: artifact) + [.separator(), show] + commands + [.separator(), trash]
  }

  @objc private func openArtifact(_ sender: NSMenuItem) {
    guard let artifact = sender.representedObject as? LocalArtifact else { return }

    onSelect(artifact)
  }

  /// The clicked artifact from its context menu, else the selected one for the menu bar's Move to Trash.
  @objc func moveFilesToTrash(_ sender: Any?) {
    let artifact = (sender as? NSMenuItem)?.representedObject as? LocalArtifact ?? selectedRows.first
    guard let artifact, let host else { return }

    Task { [weak self, services = host.services] in
      do {
        try await services.trashArtifact(artifact.folder)
      } catch {
        showError(error, as: String(localized: .appletTrashFailed(name: artifact.manifest.name)), on: self?.view.window)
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

      let found = discovery.artifacts
      let foundLibrary = library()
      guard all != found || libraryArtifacts != foundLibrary else { return }

      all = found
      libraryArtifacts = foundLibrary
      showsEmpty = found?.isEmpty == true && foundLibrary.isEmpty
      relist()
    }
    followLinks(activation)
  }

  /// Selects the artifact in `folder`, now or once the search finds it.
  func select(_ folder: String) {
    select(folder, waits: true)
    grid.select(selectedFolder)
  }

  /// Keeps the selected artifact in view, and the grid showing what the rows do.
  override func relist(animated: Bool = false) {
    super.relist(animated: animated)

    if outline.selectedRow >= 0 { outline.scrollRowToVisible(outline.selectedRow) }

    grid.show(bookmarking(sections()), selected: selectedFolder)
  }

  /// The project's and the library's items the filter text matches, pages under Pages, then applets under Applets.
  override func sections() -> [Section] {
    let found = artifacts((all ?? []) + libraryArtifacts, matching: query)
    return [Section(String(localized: .sidebarPages), rows: found.filter { !$0.isApplet }), Section(String(localized: .sidebarApplets), rows: found.filter(\.isApplet))]
  }

  override func lines(of artifact: LocalArtifact) -> Int { 2 }

  override func typeSelectTitle(of artifact: LocalArtifact) -> String? { artifact.manifest.name }

  /// The applet's icon or a page's document icon, then the name over the folder as the Files sidebar shows it: from the project, or
  /// under an added folder's name.
  override func cell(for artifact: LocalArtifact, shown: NSView?) -> NSView? {
    let cell = shown as? SidebarRowCell ?? outline.rowCell(Self.cellIdentifier, followsRowSize: true)
    let folder = artifact.folder.path
    var place = (folder as NSString).abbreviatingWithTildeInPath

    if folder == project.path {
      place = "."
    } else if folder.hasPrefix(project.path + "/") {
      place = String(folder.dropFirst(project.path.count + 1))
    } else if let added = discovery.folders.first(where: { folder == $0.path || folder.hasPrefix($0.path + "/") }) {
      place = added.lastPathComponent + folder.dropFirst(added.path.count)
    }

    cell.iconWidth = 36
    cell.show(icon: artifact.icon(points: 36))

    cell.show(title: artifact.manifest.name, subtitle: place)
    cell.subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    cell.subtitle.lineBreakMode = .byTruncatingMiddle
    cell.toolTip = folder
    return cell
  }

  override func open(_ artifact: LocalArtifact) { onSelect(artifact) }
}

extension LocalArtifact: SidebarRow {
  var linkKind: ItemLink.Kind? { .artifact }
  var linkKey: String { folder.standardizedFileURL.path }
  var linkTitle: String { manifest.name }
}
