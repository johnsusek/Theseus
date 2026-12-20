import AppKit
import TheseusCore
import TheseusUI

/// A sidebar row; the outline takes objects as items.
private final class ArtifactRow {
  let artifact: LocalArtifact

  init(_ artifact: LocalArtifact) { self.artifact = artifact }

  /// What keeps the row selected across a reload.
  var key: String { artifact.folder.path }
}

/// A project window's artifacts list: the folders in the project with an `artifact.json`, then the library's, narrowed by the filter
/// text, the pinned artifacts first under their own header. Picking a row shows it in the Viewer.
final class ArtifactsSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, LinkSource {
  var onSelect: (LocalArtifact) -> Void = { _ in }
  /// The artifacts in the library, which every project lists; reading them follows the artifacts' changes.
  var library: () -> [LocalArtifact] = { [] }
  /// Text from the filter field; only artifacts whose name or folder contains it list.
  var query = "" {
    didSet { if query != oldValue { relist() } }
  }
  let outline = ArtifactOutlineView()
  let discovery: ProjectFiles
  private let pins: LinkStore
  private var project: URL { discovery.project }
  private let empty = NSTextField(labelWithString: String(localized: .artifactsEmpty))
  /// Nil until the first search finishes.
  private var all: [LocalArtifact]?
  private var libraryArtifacts: [LocalArtifact] = []
  /// Artifact rows, under headers while something is pinned or the library has artifacts.
  private var rows: [AnyObject] = []
  private let pinnedHeader = SidebarHeader(String(localized: SidebarSection.pinnedTitle))
  private let artifactsHeader = SidebarHeader(String(localized: .sidebarArtifacts))
  private let libraryHeader = SidebarHeader(String(localized: .sidebarLibrary))
  /// The folder to select once the search finds it.
  private var pending: String?
  private var isReloading = false

  init(discovery: ProjectFiles, pins: LinkStore) {
    self.discovery = discovery
    self.pins = pins
    super.init(nibName: nil, bundle: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: LinkStore.pinsChanged, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: LinkStore.bookmarksChanged, object: nil)
  }

  @objc private func pinsChanged() { relist() }

  private func link(_ artifact: LocalArtifact) -> ItemLink { .artifact(artifact.folder, project: project, title: artifact.manifest.name) }

  var selectedFolder: URL? { (outline.item(atRow: outline.selectedRow) as? ArtifactRow)?.artifact.folder }

  var selectedLinks: [ItemLink] { outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? ArtifactRow).map { link($0.artifact) } } }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    guard let artifact = (outline.item(atRow: outline.clickedRow) as? ArtifactRow)?.artifact else { return }

    let host = view.window?.windowController as? ProjectWindowController
    let title = host?.files?.holds(artifact.folder) == true ? String(localized: .artifactMenuShowFolder) : String(localized: .changesReveal)
    let show = NSMenuItem(title: title, action: #selector(showFolder(_:)), keyEquivalent: "")
    show.target = self
    show.representedObject = artifact.folder
    let commands = host?.current?.viewer.artifactMenuItems(folder: artifact.folder) ?? []
    menu.items = linkMenuItems([link(artifact)]) + [.separator(), show] + commands
  }

  @objc private func showFolder(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }

    if let host = view.window?.windowController as? ProjectWindowController, host.files?.holds(folder) == true {
      host.revealInSidebar(folder)
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactsSidebar is built in code") }

  override func loadView() {
    outline.configureSidebar(column: "artifact", for: self, label: String(localized: .sidebarArtifacts))
    outline.backgroundColor = .clear
    outline.rowSizeStyle = .default
    outline.onReturn = { [unowned self] in openSelected() }
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    empty.isHidden = all?.isEmpty != true || !libraryArtifacts.isEmpty

    let scroll = outline.sidebarScrollView()
    let root = NSView()

    for view in [scroll, empty] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: root.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = root
  }

  func activate(_ activation: SidebarActivation) {
    keepCurrent(activation) { [weak self] _ in
      guard let self else { return }

      let found = discovery.artifacts
      let foundLibrary = library()
      guard all != found || libraryArtifacts != foundLibrary else { return }

      all = found
      libraryArtifacts = foundLibrary
      relist()
    }
  }

  /// Selects the artifact in `folder`, now or once the search finds it.
  func select(_ folder: String) {
    pending = folder
    relist()
  }

  private func relist() {
    guard isViewLoaded else { return }

    let selected = pending ?? (outline.item(atRow: outline.selectedRow) as? ArtifactRow)?.key

    empty.isHidden = all?.isEmpty != true || !libraryArtifacts.isEmpty

    let pinned = pins.pins(in: project).filter { $0.kind == .artifact }.map(\.key)
    let projectMatches = artifacts(all ?? [], matching: query).map { (artifact: $0, isLibrary: false) }
    let libraryMatches = artifacts(libraryArtifacts, matching: query).map { (artifact: $0, isLibrary: true) }
    let split = pinnedFirst(projectMatches + libraryMatches, pinned: pinned) { $0.artifact.folder.standardizedFileURL.path }
    let rest = split.rest.filter { !$0.isLibrary }.map { ArtifactRow($0.artifact) }
    let libraryRows = split.rest.filter { $0.isLibrary }.map { ArtifactRow($0.artifact) }
    let pinnedRows: [AnyObject] = split.pinned.isEmpty ? [] : [pinnedHeader] + split.pinned.map { ArtifactRow($0.artifact) }
    let restHeader: [AnyObject] = rest.isEmpty || (pinnedRows.isEmpty && libraryRows.isEmpty) ? [] : [artifactsHeader]
    let libraryHeaderRows: [AnyObject] = libraryRows.isEmpty ? [] : [libraryHeader]

    rows = pinnedRows + restHeader + rest + libraryHeaderRows + libraryRows
    isReloading = true
    outline.reloadData()

    if let selected, let index = rows.firstIndex(where: { ($0 as? ArtifactRow)?.key == selected }) {
      outline.selectRowIndexes([index], byExtendingSelection: false)
      outline.scrollRowToVisible(index)

      pending = nil
    } else {
      // A reload keeps the selected row's index, which may now be a header's.
      outline.deselectAll(nil)
    }

    isReloading = false
  }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? rows.count : 0 }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { rows[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { outlineView.item(atRow: $0) is ArtifactRow })
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { item is SidebarHeader ? 26 : outlineView.rowHeight + 12 }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? ArtifactRow)?.artifact.manifest.name }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    guard let row = item as? ArtifactRow else { return nil }

    let identifier = NSUserInterfaceItemIdentifier("artifact")
    let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? ArtifactCell ?? ArtifactCell(identifier)

    cell.show(row.artifact, in: project, notes: discovery.notesFolder)
    cell.bookmark.isBookmarked = pins.isBookmarked(.artifact, project: project, key: row.artifact.folder.path)
    return cell
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading else { return }

    openSelected()
  }

  private func openSelected() {
    guard let row = outline.item(atRow: outline.selectedRow) as? ArtifactRow else { return }

    onSelect(row.artifact)
  }
}

final class ArtifactOutlineView: ReturnOutlineView {
  override func mouseDown(with event: NSEvent) {
    let clicked = row(at: convert(event.locationInWindow, from: nil))
    let wasSelected = clicked >= 0 && clicked == selectedRow
    super.mouseDown(with: event)

    if wasSelected && clicked == selectedRow && event.clickCount == 1 { onReturn() }
  }
}

/// A row: the name over the folder, relative to the project.
private final class ArtifactCell: NSTableCellView {
  private let subtitle = NSTextField(labelWithString: "")
  let bookmark = BookmarkBadge()

  init(_ identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier

    let title = NSTextField(labelWithString: "")
    let column = NSStackView(views: [title, subtitle])

    title.lineBreakMode = .byTruncatingTail
    subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    subtitle.textColor = .secondaryLabelColor
    subtitle.lineBreakMode = .byTruncatingMiddle
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 1
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    textField = title
    NSLayoutConstraint.activate([
      column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      column.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      column.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
    bookmark.place(in: self, after: column, before: trailingAnchor, inset: 6)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactCell is built in code") }

  /// The subtitle is the artifact's folder as the Files sidebar shows it: from the project, or under Notes.
  func show(_ artifact: LocalArtifact, in project: URL, notes: URL?) {
    let folder = artifact.folder.path
    var place = (folder as NSString).abbreviatingWithTildeInPath

    if folder == project.path {
      place = "."
    } else if folder.hasPrefix(project.path + "/") {
      place = String(folder.dropFirst(project.path.count + 1))
    } else if let notes = notes?.standardizedFileURL.path, folder == notes || folder.hasPrefix(notes + "/") {
      place = String(localized: .filesNotes) + folder.dropFirst(notes.count)
    }

    textField?.stringValue = artifact.manifest.name
    subtitle.stringValue = place
    toolTip = folder
  }
}
