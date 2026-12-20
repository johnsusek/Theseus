import AppKit
import FolderKit
import Quartz
import TheseusCore
import TheseusUI

/// One item in the file tree. Nodes keep their identity across relistings, so expansion and selection survive a change on disk.
@MainActor
final class FileNode {
  let url: URL
  var entry: DirectoryEntry
  var path: String { url.path }
  var name: String { url.lastPathComponent }
  var isFolder: Bool { entry.isCascadable }

  init(_ entry: DirectoryEntry) {
    url = entry.url.standardizedFileURL
    self.entry = entry
  }
}

/// A pinned file or folder's row in the Pinned group. It is its own object because the outline knows an item by identity, and a
/// `FileNode` already has its place in the tree.
@MainActor
final class PinnedFileRow {
  let url: URL
  var path: String { url.path }

  init(_ url: URL) { self.url = url }
}

/// The project's files as an outline. Folders list when first expanded and follow their changes on disk; expanded folders are
/// remembered per project, and filtering leaves them as they were. Selecting a file shows it in the Viewer, Return or a double-click opens it
/// and Space shows the selection in Quick Look, which follows the selection. Files git has changes to carry a dot, as do the folders holding them, and
/// git-ignored and hidden items are dimmed. With pins, the tree goes under a Files group below a Pinned group holding a row per pinned
/// file or folder, which the filters narrow as they do the tree.
final class FileSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate, LinkSource {
  let root: URL
  let rootPath: String
  let viewSettings: ProjectViewSettings
  let git: UncommittedFiles
  private let pins: LinkStore
  private var pinnedRows: [PinnedFileRow] = []
  private let pinnedHeader = SidebarHeader(String(localized: SidebarSection.pinnedTitle))
  private let filesHeader = SidebarHeader(String(localized: .sidebarFiles))
  let outline = FileOutlineView()
  let panelControl = QuickLook()
  let actions = FileActions()
  var onSelect: (URL) -> Void = { _ in }
  private(set) var listings: [String: [FileNode]] = [:]
  private var watchedPaths: Set<String> = []
  private var watchers: [String: Task<Void, Never>] = [:]
  /// Folders FSEvents would not watch, listed once and marked until a later expand watches them.
  private var unwatched: Set<String> = []
  /// Files git has changes to and the folders holding them.
  private var changed: [String: FileChange] = [:]
  private var changedOnly = false
  /// Paths whose name contains the filter field's text, the folders holding them and everything in a matching folder; nil while the
  /// field is empty.
  private var matches: Set<String>?
  private var search: Task<Void, Never>?
  var query = "" {
    didSet { if query != oldValue { find(query) } }
  }
  /// The git-ignored paths, which a name search leaves out unless a `.ignore` rule brings them back.
  private var ignored: Set<String> = []
  /// The rules of the project's `.ignore` file.
  private var rules: [IgnoreRule] = []
  private var ignoreRefresh: Task<Void, Never>?
  private var isActive = false
  /// True while the tree reloads rows or selects a file the Viewer shows, so the selection doesn't show it again.
  private var isReloading = false
  /// A folder or file to select once it lists, and whether to start renaming it.
  var pendingSelection: (path: String, renames: Bool)?
  /// A file the Viewer shows, to select once the folders holding it have listed.
  private var revealing: String?
  /// The item whose name is being edited in place.
  var renaming: FileNode?
  lazy var drops = FileDropController(directoryURL: root, allowsDrops: true) { [weak self] error, action, name in self?.actions.showError(error, action, names: name.map { [$0] } ?? []) }
  private var expandedKey: String { "FilesExpanded \(rootPath)" }
  private var expanded: Set<String> {
    get { Set(UserDefaults.standard.stringArray(forKey: expandedKey) ?? []) }
    set { UserDefaults.standard.set(newValue.sorted(), forKey: expandedKey) }
  }

  init(root: URL, viewSettings: ProjectViewSettings, git: UncommittedFiles, pins: LinkStore) {
    self.viewSettings = viewSettings
    self.git = git
    self.pins = pins
    self.root = root.standardizedFileURL
    rootPath = self.root.path
    super.init(nibName: nil, bundle: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(refreshPins), name: LinkStore.pinsChanged, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(bookmarksChanged), name: LinkStore.bookmarksChanged, object: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("FileSidebar is built in code") }

  isolated deinit {
    for watcher in watchers.values { watcher.cancel() }

    ignoreRefresh?.cancel()
    search?.cancel()
  }

  override func loadView() {
    outline.configureSidebar(column: "file", for: self, label: String(localized: .sidebarFiles))
    outline.backgroundColor = .clear
    outline.allowsMultipleSelection = true
    outline.allowsEmptySelection = true
    outline.target = self
    outline.doubleAction = #selector(openClicked(_:))
    outline.onReturn = { [unowned self] in
      guard selectedNodes.count == 1, let node = selectedNodes.first else { return NSSound.beep() }

      beginRename(node)
    }
    outline.onOpen = { [unowned self] in openItems(selectedURLs) }
    outline.onSpace = { [unowned self] in panelControl.toggle(from: outline) }
    outline.onCancel = { [unowned self] in panelControl.close() }
    panelControl.items = { [unowned self] in selectedURLs.map { $0 as NSURL } }
    panelControl.sourceFrame = { [unowned self] item in
      let row = item.previewItemURL.flatMap { node(forPath: $0.path) }.map(outline.row(forItem:)) ?? -1
      guard row >= 0, let window = outline.window else { return nil }

      return window.convertToScreen(outline.convert(outline.rect(ofRow: row), to: nil))
    }
    panelControl.onKey = { [unowned self] event in outline.keyDown(with: event) }
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    connectActions()
    keepCurrent(self) { sidebar in
      guard sidebar.viewSettings.changedFilesOnly != sidebar.changedOnly else { return }

      sidebar.changedOnly = sidebar.viewSettings.changedFilesOnly
      sidebar.reloadFiltered()
    }
    keepCurrent(self) { sidebar in
      let paths = markedPaths(sidebar.git.paths, root: sidebar.root)
      guard paths != sidebar.changed else { return }

      sidebar.changed = paths

      // Reloading rows would end a rename in progress, and the rename's own change reloads them after.
      if sidebar.changedOnly, sidebar.renaming == nil { sidebar.reloadFiltered() } else { sidebar.refreshCells() }
    }
    outline.registerForDraggedTypes([.fileURL] + DroppedContent.pasteboardTypes)
    outline.setDraggingSourceOperationMask([.copy, .link, .generic], forLocal: false)
    outline.setDraggingSourceOperationMask(.every, forLocal: true)

    let scroll = outline.sidebarScrollView()
    view = scroll
  }

  /// Starts listing the first time the files show.
  func activate() {
    guard !isActive else { return }

    isActive = true
    watch(rootPath)
    refreshPins()
  }

  // MARK: Pins

  /// The pinned rows the filters let through; with none, the tree is the outline's top level.
  private var shownPins: [PinnedFileRow] {
    guard isFiltered else { return pinnedRows }

    return pinnedRows.filter { (!changedOnly || changed[$0.path] != nil) && matches?.contains($0.path) != false }
  }

  /// The outline item whose children are the project folder's: the Files group while pins show, else the top level.
  private var rootItem: AnyObject? { shownPins.isEmpty ? nil : filesHeader }

  /// Lists the project's pinned files and folders anew when they changed, keeping each row's object.
  @objc private func refreshPins() {
    guard isActive else { return }

    let urls = pins.pins(in: root).filter { $0.kind == .file }.map { URL(filePath: $0.key) }
    guard urls.map(\.path) != pinnedRows.map(\.path) else { return }

    let old = Dictionary(pinnedRows.map { ($0.path, $0) }) { first, _ in first }
    pinnedRows = urls.map { old[$0.path] ?? PinnedFileRow($0) }
    reloadFiltered()
  }

  private func expandHeaders() {
    for header in [pinnedHeader, filesHeader] where outline.row(forItem: header) >= 0 { outline.expandItem(header) }
  }

  var selectedLinks: [ItemLink] { selectedURLs.map { .file($0, project: root) } }

  // MARK: Listing

  func node(at row: Int) -> FileNode? { outline.item(atRow: row) as? FileNode }
  var selectedNodes: [FileNode] { outline.selectedRowIndexes.compactMap(node(at:)) }
  /// The selected tree and pinned rows' items.
  var selectedURLs: [URL] { outline.selectedRowIndexes.compactMap(url(at:)) }
  func url(at row: Int) -> URL? { node(at: row)?.url ?? (outline.item(atRow: row) as? PinnedFileRow)?.url }
  func folderPath(of item: Any?) -> String { (item as? FileNode)?.path ?? rootPath }

  /// An outline item's rows: the groups at the top while pins show, the pinned rows, or a folder's shown items.
  private func children(of item: Any?) -> [AnyObject] {
    if item == nil, !shownPins.isEmpty { return [pinnedHeader, filesHeader] }

    if item as? SidebarHeader === pinnedHeader { return shownPins }

    if item is PinnedFileRow { return [] }

    return visible(folderPath(of: item))
  }
  func node(forPath path: String) -> FileNode? { listings[(path as NSString).deletingLastPathComponent]?.first { $0.path == path } }

  /// Lists `path` now and again on every change to it, until the folder goes away or closes. A folder only a filter opened lists once,
  /// because a filter can open hundreds and FSEvents allows 512 streams per process.
  private func watch(_ path: String) {
    watchedPaths.insert(path)
    guard watchers[path] == nil else { return }

    let folder = URL(filePath: path, directoryHint: .isDirectory)

    if isFiltered, path != rootPath, !expanded.contains(path) {
      Task { [weak self] in
        let entries = await Task.detached { DirectoryEntry.enumerate(directory: folder, order: ListingOrder(), showsHiddenFiles: true) }.value
        guard let self, watchedPaths.contains(path) else { return }

        apply(entries, to: path)
      }
      return
    }

    log.debug("Files list watches \(path, privacy: .public), \(FolderWatcher.openStreams.withLock { $0 }) folder streams open")
    watchers[path] = Task { [weak self] in
      guard !Task.isCancelled else { return }

      do {
        for try await _ in FolderWatcher.changes(in: folder) {
          let entries = await Task.detached { DirectoryEntry.enumerate(directory: folder, order: ListingOrder(), showsHiddenFiles: true) }.value
          guard !Task.isCancelled, let self else { return }

          apply(entries, to: path)
        }
      } catch {
        guard !Task.isCancelled, let self else { return }

        log.error("Files list is not watching \(path, privacy: .public): \(String(describing: error), privacy: .public), \(FolderWatcher.openStreams.withLock { $0 }) folder streams open")
        watchers[path] = nil
        unwatched.insert(path)
        refreshCells()
      }
    }
  }

  private func apply(_ entries: [DirectoryEntry], to path: String) {
    let selection = selectedNodes
    let old = Dictionary((listings[path] ?? []).map { ($0.path, $0) }) { first, _ in first }
    let fresh = entries.filter { !skippedFileNames.contains($0.url.lastPathComponent) }.map { entry in
      let node = old[entry.url.standardizedFileURL.path] ?? FileNode(entry)
      node.entry = entry
      return node
    }
    let kept = Set(fresh.map(\.path))

    for gone in old.keys where !kept.contains(gone) { forget(gone) }

    for child in fresh where !child.isFolder && watchedPaths.contains(child.path) { forget(child.path) }

    // The first listing of a folder appears at once; later changes to an open folder animate.
    let isFirst = listings[path] == nil
    let before = visible(path)
    let item = path == rootPath ? rootItem : node(forPath: path)
    isReloading = true

    if !isFirst, path == rootPath || (item as? FileNode).map(outline.isItemExpanded) == true {
      let children = { [unowned self] (folder: AnyObject?) -> [AnyObject] in visible((folder as? FileNode)?.path ?? rootPath) }
      outline.animateChildren(of: item, oldChildren: { $0 === item ? before : children($0) }, newChildren: children) { listings[path] = fresh }
      refreshCells()
    } else {
      listings[path] = fresh
      outline.reloadItem(item, reloadChildren: true)
    }

    expandHeaders()

    let remembered = expanded

    for child in fresh where child.isFolder && remembered.contains(child.path) && !outline.isItemExpanded(child) { outline.expandItem(child) }

    if isFiltered { expandShown(in: path) }

    restoreSelection(selection)
    isReloading = false
    selectPending(in: fresh)
    continueReveal()
    scheduleIgnoreRefresh()
    // A pinned item may have come or gone when names did. Locating pins reads their bookmark data, so a change that only rewrites files skips it.
    if Set(old.keys) != kept { refreshPins() }
  }

  /// Stops following a folder that went away, and everything listed under it.
  private func forget(_ path: String) {
    for listed in watchedPaths where listed == path || listed.hasPrefix(path + "/") {
      watchedPaths.remove(listed)
      unwatched.remove(listed)
      watchers.removeValue(forKey: listed)?.cancel()
      listings[listed] = nil
    }
  }

  private func selectPending(in nodes: [FileNode]) {
    guard let pending = pendingSelection, let node = nodes.first(where: { $0.path == pending.path }) else { return }

    pendingSelection = nil
    let row = outline.row(forItem: node)
    guard row >= 0 else { return }

    outline.selectRowIndexes([row], byExtendingSelection: false)
    outline.scrollRowToVisible(row)

    if pending.renames { beginRename(node) }
  }

  /// Whether `url` is inside the project the tree lists.
  func holds(_ url: URL) -> Bool { url.standardizedFileURL.path.hasPrefix(rootPath + "/") }

  /// Selects a file of the project, opening the folders that hold it.
  func reveal(_ url: URL) {
    let path = url.standardizedFileURL.path
    guard path.hasPrefix(rootPath + "/"), selectedNodes.map(\.path) != [path] else { return }

    revealing = path
    continueReveal()
  }

  /// Opens the folders down to the file being revealed as far as they have listed, and selects it once it is in a listing. A file the
  /// tree lacks or hides behind a filter is given up.
  private func continueReveal() {
    guard let path = revealing else { return }

    var folder = rootPath

    for name in path.dropFirst(rootPath.count + 1).split(separator: "/") {
      guard let listing = listings[folder] else { return }

      guard let node = listing.first(where: { $0.name == name }), outline.row(forItem: node) >= 0 else {
        revealing = nil
        return
      }

      if node.path == path { break }

      outline.expandItem(node)
      folder = node.path
    }

    revealing = nil
    guard let node = node(forPath: path) else { return }

    let row = outline.row(forItem: node)

    isReloading = true
    outline.selectRowIndexes([row], byExtendingSelection: false)
    isReloading = false
    outline.scrollRowToVisible(row)
  }

  /// Asks git which items it ignores and rereads `.ignore`, shortly after the last change, so a build that writes many files asks once.
  private func scheduleIgnoreRefresh() {
    ignoreRefresh?.cancel()
    ignoreRefresh = Task { [weak self, root] in
      do {
        try await Task.sleep(for: .milliseconds(400))
      } catch {
        return
      }

      guard !Task.isCancelled else { return }

      let found = await gitIgnoredPaths(root: root)
      let read = ignoreRules(root: root)
      guard !Task.isCancelled, let self else { return }

      if found != ignored || read != rules {
        ignored = found
        rules = read
        refreshCells()
      }

      // A name search walks the disk once, so items added since need a new walk. A rename ends with a change that comes back here.
      if !query.isEmpty, renaming == nil { find(query) }
    }
  }

  private var isFiltered: Bool { changedOnly || matches != nil }

  /// The listed items the tree shows: all of them, or with a filter on, the changed or matching files and the folders holding them.
  /// An item just made or renamed shows through a filter until it has been selected and named.
  private func visible(_ path: String) -> [FileNode] {
    let nodes = listings[path] ?? []
    guard isFiltered else { return nodes }

    return nodes.filter { node in
      if node === renaming || node.path == pendingSelection?.path { return true }

      return (!changedOnly || changed[node.path] != nil) && matches?.contains(node.path) != false
    }
  }

  /// Walks the project, leaving out git-ignored items that `.ignore` does not bring back, for names containing `query` shortly after the last keystroke.
  private func find(_ query: String) {
    search?.cancel()
    guard !query.isEmpty else {
      matches = nil
      return reloadFiltered()
    }

    search = Task { [weak self, root, ignored] in
      do {
        try await Task.sleep(for: .milliseconds(150))
      } catch {
        return
      }

      guard !Task.isCancelled else { return }

      let found = await matchingPaths(query, root: root, ignored: ignored)
      guard !Task.isCancelled, let self else { return }

      matches = found
      reloadFiltered()
    }
  }

  /// Reloads the rows, opening every shown folder while filtered and going back to the remembered folders once the filter is off.
  private func reloadFiltered() {
    let selection = selectedNodes
    isReloading = true
    outline.reloadData()

    if isFiltered {
      expandHeaders()
      expandShown(in: rootPath)
    } else {
      outline.collapseItem(nil, collapseChildren: true)
      expandHeaders()
      expandRemembered(in: rootPath, remembered: expanded)
    }

    restoreSelection(selection)
    isReloading = false
    unwatchClosed()
  }

  /// Stops watching the folders the tree no longer shows open, or that only a filter opened. A folder that opens again watches anew.
  private func unwatchClosed() {
    let remembered = expanded

    for path in watchers.keys where path != rootPath {
      let isOpen = node(forPath: path).map { outline.row(forItem: $0) >= 0 && outline.isItemExpanded($0) } == true

      if !isOpen || (isFiltered && !remembered.contains(path)) { watchers.removeValue(forKey: path)?.cancel() }
    }
  }

  /// Watches the folders under `path` that stayed open while a folder holding them was closed.
  private func watchOpen(in path: String) {
    for folder in listings[path] ?? [] where folder.isFolder && outline.isItemExpanded(folder) {
      watch(folder.path)
      watchOpen(in: folder.path)
    }
  }

  private func restoreSelection(_ nodes: [FileNode]) {
    let rows = IndexSet(nodes.map(outline.row(forItem:)).filter { $0 >= 0 })
    guard rows != outline.selectedRowIndexes else { return }

    outline.selectRowIndexes(rows, byExtendingSelection: false)
  }

  private func expandRemembered(in path: String, remembered: Set<String>) {
    for folder in listings[path] ?? [] where folder.isFolder && remembered.contains(folder.path) {
      outline.expandItem(folder)
      expandRemembered(in: folder.path, remembered: remembered)
    }
  }

  /// Opens every shown folder under `path`, so each changed or matching file is in view; folders not listed yet open as their
  /// listings arrive.
  private func expandShown(in path: String) {
    for folder in visible(path) where folder.isFolder {
      outline.expandItem(folder)
      expandShown(in: folder.path)
    }
  }

  @objc private func bookmarksChanged() { refreshCells() }

  private func refreshCells() {
    guard isViewLoaded else { return }

    for row in 0..<outline.numberOfRows {
      guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCell else { continue }

      if let node = node(at: row) { show(node, in: cell) }

      if let pinned = outline.item(atRow: row) as? PinnedFileRow { show(pinned, in: cell) }
    }
  }

  private func show(_ node: FileNode, in cell: FileCell) {
    let dimmed = node.entry.isHidden || node.name.hasPrefix(".") || isIgnored(node.path, isFolder: node.isFolder, in: ignored, rules: rules, root: rootPath)
    cell.show(name: node.name, icon: NSWorkspace.shared.icon(forFile: node.path), dimmed: dimmed, change: changed[node.path], unwatched: unwatched.contains(node.path))
    cell.bookmark.isBookmarked = pins.isBookmarked(.file, project: root, key: node.path)
  }

  /// A pinned row: its name, then its folder relative to the project in the secondary color.
  private func show(_ pinned: PinnedFileRow, in cell: FileCell) {
    let folder = pinned.url.deletingLastPathComponent().path
    let place = folder == rootPath ? nil : folder.hasPrefix(rootPath + "/") ? String(folder.dropFirst(rootPath.count + 1)) : (folder as NSString).abbreviatingWithTildeInPath

    cell.show(name: pinned.url.lastPathComponent, icon: NSWorkspace.shared.icon(forFile: pinned.path), dimmed: false, change: changed[pinned.path], unwatched: false, detail: place)
    cell.bookmark.isBookmarked = pins.isBookmarked(.file, project: root, key: pinned.path)
    cell.toolTip = pinned.path
  }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(of: item).count }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { children(of: item)[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is SidebarHeader || (item as? FileNode)?.isFolder == true }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { !(item is SidebarHeader) }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { !(outlineView.item(atRow: $0) is SidebarHeader) })
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    let cell = outlineView.makeView(withIdentifier: FileCell.identifier, owner: nil) as? FileCell ?? FileCell()

    if let pinned = item as? PinnedFileRow {
      show(pinned, in: cell)
      return cell
    }

    guard let node = item as? FileNode else { return nil }

    show(node, in: cell)
    cell.toolTip = nil
    cell.textField?.delegate = self
    return cell
  }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? FileNode)?.name ?? (item as? PinnedFileRow)?.url.lastPathComponent }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }

    // A folder whose watch failed tries again each time it opens.
    if unwatched.remove(node.path) != nil { refreshCells() }

    if !isFiltered, !isReloading { expanded.insert(node.path) }

    watch(node.path)
    watchOpen(in: node.path)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard let node = notification.userInfo?["NSObject"] as? FileNode, !isReloading else { return }

    unwatchClosed()
    guard !isFiltered else { return }

    expanded.remove(node.path)
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading else { return }

    panelControl.refresh()

    let rows = outline.selectedRowIndexes
    guard rows.count == 1, let row = rows.first else { return }

    // A pinned folder shows where it is in the tree.
    if let pinned = outline.item(atRow: row) as? PinnedFileRow {
      return isFolder(pinned.url) ? reveal(pinned.url) : onSelect(pinned.url)
    }

    guard let node = node(at: row), !node.isFolder else { return }

    onSelect(node.url)
  }

  private func isFolder(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
  }

  @objc private func openClicked(_ sender: Any?) {
    guard let url = url(at: outline.clickedRow) else { return }

    openItems([url])
  }

  // MARK: Quick Look

  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { panelControl.accepts } }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.begin(panel) } }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { panelControl.end(panel) } }
}

/// A file row: icon, name, and a dot colored by how git sees the file or what changed inside the folder.
final class FileCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("FileCell")
  private let mark = MarkView()
  private let detail = NSTextField(labelWithString: "")
  let bookmark = BookmarkBadge()

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")
    name.lineBreakMode = .byTruncatingMiddle
    name.cell?.isScrollable = false
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    detail.textColor = .secondaryLabelColor
    detail.lineBreakMode = .byTruncatingHead
    detail.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
    imageView = icon
    textField = name

    for view in [icon, name, detail, mark] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),
      name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
      name.centerYAnchor.constraint(equalTo: centerYAnchor),
      detail.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 5),
      detail.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
      mark.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      mark.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
    bookmark.place(in: self, after: detail, before: mark.leadingAnchor)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("FileCell is built in code") }

  /// `detail` follows the name in the secondary color.
  func show(name: String, icon: NSImage, dimmed: Bool, change: FileChange?, unwatched: Bool, detail: String? = nil) {
    if unwatched {
      mark.show(Mark(symbol: "exclamationmark.triangle.fill", tint: .systemYellow, size: 11, label: String(localized: .filesNotWatching)))
    } else {
      mark.show(change.map { Mark.dot($0.color, label: $0.title) })
    }

    imageView?.image = icon
    imageView?.alphaValue = dimmed ? 0.5 : 1
    // A name being edited keeps what the user typed.
    guard textField?.currentEditor() == nil else { return }

    textField?.stringValue = name
    textField?.textColor = dimmed ? .tertiaryLabelColor : .labelColor
    self.detail.stringValue = detail ?? ""
  }}

/// The file tree's outline, Finder-style: Return renames, Cmd-Down opens, Space toggles Quick Look and Escape closes it.
final class FileOutlineView: NSOutlineView {
  var onReturn: () -> Void = {}
  var onOpen: () -> Void = {}
  var onSpace: () -> Void = {}
  var onCancel: () -> Void = {}

  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    switch event.keyCode {
    case 36, 76: onReturn()
    case 125 where modifiers == .command: onOpen()
    case 49 where modifiers.isEmpty: onSpace()
    default: super.keyDown(with: event)
    }
  }

  override func cancelOperation(_ sender: Any?) { onCancel() }
}
