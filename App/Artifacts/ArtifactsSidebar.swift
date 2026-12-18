import AppKit
import TheseusCore
import TheseusUI

/// A sidebar row, an artifact or an extension's Viewer tab; the outline takes objects as items.
private final class ArtifactRow {
  enum Content {
    case artifact(LocalArtifact)
    case tab(ExtensionTabEntry)
  }

  let content: Content

  init(_ content: Content) { self.content = content }

  var artifact: LocalArtifact? {
    guard case .artifact(let artifact) = content else { return nil }

    return artifact
  }

  /// What keeps the row selected across a reload.
  var key: String {
    switch content {
    case .artifact(let artifact): artifact.folder.path
    case .tab(let tab): tab.address.url.absoluteString
    }
  }

  var title: String {
    switch content {
    case .artifact(let artifact): artifact.manifest.name
    case .tab(let tab): tab.title
    }
  }
}

/// A project window's artifacts list: the folders in the project with an `artifact.json`, then the Viewer tabs of its running
/// extensions, narrowed by the filter text, the pinned artifacts first under their own header. Picking a row shows it in the Viewer.
final class ArtifactsSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, LinkSource {
  var onSelect: (LocalArtifact) -> Void = { _ in }
  var onSelectTab: (ExtensionTabEntry) -> Void = { _ in }
  /// The Viewer tabs of the window's running extensions; reading them follows the extensions' changes.
  var extensionTabs: () -> [ExtensionTabEntry] = { [] }
  /// Text from the filter field; only artifacts whose name or folder contains it list.
  var query = "" {
    didSet { if query != oldValue { relist() } }
  }
  let outline = NSOutlineView()
  let discovery: ProjectFiles
  private let pins: LinkStore
  private var project: URL { discovery.project }
  private let empty = NSTextField(labelWithString: String(localized: .artifactsEmpty))
  /// Nil until the first search finishes.
  private var all: [LocalArtifact]?
  private var tabs: [ExtensionTabEntry] = []
  /// Artifact rows, under headers while something is pinned.
  private var rows: [AnyObject] = []
  private let pinnedHeader = SidebarHeader(String(localized: SidebarSection.pinnedTitle))
  private let artifactsHeader = SidebarHeader(String(localized: .sidebarArtifacts))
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

  private func link(_ artifact: LocalArtifact) -> ItemLink { ItemLink(.artifact, project: project, key: artifact.folder.path, title: artifact.manifest.name) }

  var selectedLinks: [ItemLink] { outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? ArtifactRow)?.artifact.map(link) } }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    guard let artifact = (outline.item(atRow: outline.clickedRow) as? ArtifactRow)?.artifact else { return }

    let show = NSMenuItem(title: String(localized: .artifactMenuShowFolder), action: #selector(showFolder(_:)), keyEquivalent: "")
    show.target = self
    show.representedObject = artifact.folder
    menu.items = linkMenuItems([link(artifact)]) + [.separator(), show]
  }

  @objc private func showFolder(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }
    (view.window?.windowController as? ProjectWindowController)?.revealInSidebar(folder)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactsSidebar is built in code") }

  override func loadView() {
    outline.configureSidebar(column: "artifact", for: self, label: String(localized: .sidebarArtifacts))
    outline.backgroundColor = .clear
    outline.rowSizeStyle = .default
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    empty.isHidden = all?.isEmpty != true || !tabs.isEmpty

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
      let foundTabs = extensionTabs()
      guard all != found || tabs != foundTabs else { return }

      all = found
      tabs = foundTabs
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

    empty.isHidden = all?.isEmpty != true || !tabs.isEmpty

    let pinned = pins.pins(in: project).filter { $0.kind == .artifact }.map(\.key)
    let split = pinnedFirst(artifacts(all ?? [], matching: query), pinned: pinned) { $0.folder.standardizedFileURL.path }
    let matchingTabs = tabs.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.extensionName.localizedCaseInsensitiveContains(query) }
    let rest = split.rest.map { ArtifactRow(.artifact($0)) } + matchingTabs.map { ArtifactRow(.tab($0)) }

    let restHeader: [AnyObject] = rest.isEmpty ? [] : [artifactsHeader]

    rows = split.pinned.isEmpty ? rest : [pinnedHeader] + split.pinned.map { ArtifactRow(.artifact($0)) } + restHeader + rest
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

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? ArtifactRow)?.title }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    guard let row = item as? ArtifactRow else { return nil }

    let identifier = NSUserInterfaceItemIdentifier("artifact")
    let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? ArtifactCell ?? ArtifactCell(identifier)

    switch row.content {
    case .artifact(let artifact): cell.show(artifact, in: project)
    case .tab(let tab): cell.show(tab)
    }

    cell.bookmark.isBookmarked = row.artifact.map { pins.isBookmarked(.artifact, project: project, key: $0.folder.path) } ?? false
    return cell
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading, let row = outline.item(atRow: outline.selectedRow) as? ArtifactRow else { return }

    switch row.content {
    case .artifact(let artifact): onSelect(artifact)
    case .tab(let tab): onSelectTab(tab)
    }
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

  func show(_ artifact: LocalArtifact, in project: URL) {
    let folder = artifact.folder.path
    let relative = folder.hasPrefix(project.path + "/") ? String(folder.dropFirst(project.path.count + 1)) : (folder as NSString).abbreviatingWithTildeInPath

    textField?.stringValue = artifact.manifest.name
    subtitle.stringValue = folder == project.path ? "." : relative
    toolTip = folder
  }

  /// An extension's tab: its title over the extension's name.
  func show(_ tab: ExtensionTabEntry) {
    textField?.stringValue = tab.title
    subtitle.stringValue = tab.extensionName
    toolTip = tab.address.url.absoluteString
  }
}
