import AppKit
import FolderKit
import Subprocess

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

/// Which files a tree shows, with the folders that hold them: every file, the ones git has uncommitted changes to, or the ones Claude
/// changed in the session on screen.
enum FileScope: Int, Codable {
  case all, uncommitted, session
}

/// The project's files as an outline. Folders list when first expanded and follow their changes on disk; expanded folders are
/// remembered per project, and filtering leaves them as they were. Selecting a file previews it, Return or a double-click opens it
/// and Space shows Quick Look. Files Claude changed in the shown session carry a dot, as do the folders holding them, and
/// git-ignored and hidden items are dimmed.
final class FileSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
  static let skippedNames: Set<String> = [".git", ".DS_Store"]
  let root: URL
  let rootPath: String
  let filters: WindowFilters
  let outline = FileOutlineView()
  let quickLook = FolderQuickLookController()
  let actions = FileActions()
  var onPreview: (URL) -> Void = { _ in }
  var onOpenTab: (URL) -> Void = { _ in }
  /// Paths of files Claude changed in the shown session.
  var changedFiles: [String] = [] {
    didSet {
      guard changedFiles != oldValue else { return }

      marked = markedPaths(changedFiles, root: root)
      guard scope == .session else { return refreshCells() }

      reloadFiltered()
    }
  }

  private(set) var listings: [String: [FileNode]] = [:]
  private var watchers: [String: Task<Void, Never>] = [:]
  private var marked: Set<String> = []
  /// Files git has uncommitted changes to and the folders holding them, followed while the tree shows only those.
  private var uncommitted: Set<String> = []
  private var gitWatch: Task<Void, Never>?
  private var scope = FileScope.all
  /// Paths whose name contains the filter field's text, the folders holding them and everything in a matching folder; nil while the
  /// field is empty.
  private var matches: Set<String>?
  private var search: Task<Void, Never>?
  var query = "" {
    didSet { if query != oldValue { find(query) } }
  }
  private var ignored: Set<String> = []
  private var ignoreRefresh: Task<Void, Never>?
  private var isActive = false
  /// True while the tree reloads rows or selects a file the Viewer shows, so the selection doesn't preview.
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

  init(root: URL, filters: WindowFilters) {
    self.filters = filters
    self.root = root.standardizedFileURL
    rootPath = self.root.path
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("FileSidebar is built in code") }

  isolated deinit {
    for watcher in watchers.values { watcher.cancel() }

    ignoreRefresh?.cancel()
    search?.cancel()
    gitWatch?.cancel()
  }

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
    column.resizingMask = .autoresizingMask
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.style = .sourceList
    outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    outline.allowsMultipleSelection = true
    outline.allowsEmptySelection = true
    outline.dataSource = self
    outline.delegate = self
    outline.target = self
    outline.action = #selector(previewClicked(_:))
    outline.doubleAction = #selector(openClicked(_:))
    outline.onReturn = { [unowned self] in
      guard selectedNodes.count == 1, let node = selectedNodes.first else { return NSSound.beep() }

      beginRename(node)
    }
    outline.onOpen = { [unowned self] in openItems(selectedNodes.map(\.url)) }
    outline.onSpace = { [unowned self] in toggleQuickLook() }
    outline.onCancel = { [unowned self] in quickLook.close() }
    outline.setAccessibilityLabel(String(localized: .sidebarFiles))
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    connectActions()
    keepCurrent(self) { $0.filter($0.filters.fileScope) }
    outline.registerForDraggedTypes([.fileURL] + DroppedContent.pasteboardTypes)
    outline.setDraggingSourceOperationMask([.copy, .link, .generic], forLocal: false)
    outline.setDraggingSourceOperationMask(.every, forLocal: true)

    let scroll = NSScrollView()
    scroll.documentView = outline
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = scroll
  }

  /// Starts listing the first time the files show.
  func activate() {
    guard !isActive else { return }

    isActive = true
    watch(rootPath)
  }

  // MARK: Listing

  func node(at row: Int) -> FileNode? { outline.item(atRow: row) as? FileNode }
  var selectedNodes: [FileNode] { outline.selectedRowIndexes.compactMap(node(at:)) }
  func folderPath(of item: Any?) -> String { (item as? FileNode)?.path ?? rootPath }
  func node(forPath path: String) -> FileNode? { listings[(path as NSString).deletingLastPathComponent]?.first { $0.path == path } }

  /// Lists `path` now and again on every change to it, until the folder goes away.
  private func watch(_ path: String) {
    guard watchers[path] == nil else { return }

    let folder = URL(filePath: path, directoryHint: .isDirectory)
    watchers[path] = Task { [weak self] in
      for await _ in FolderWatcher.changes(in: folder) {
        let entries = await Task.detached { DirectoryEntry.enumerate(directory: folder, order: ListingOrder(), showsHiddenFiles: true) }.value
        guard !Task.isCancelled, let self else { return }

        apply(entries, to: path)
      }
    }
  }

  private func apply(_ entries: [DirectoryEntry], to path: String) {
    let old = Dictionary((listings[path] ?? []).map { ($0.path, $0) }) { first, _ in first }
    let fresh = entries.filter { !Self.skippedNames.contains($0.url.lastPathComponent) }.map { entry in
      let node = old[entry.url.standardizedFileURL.path] ?? FileNode(entry)
      node.entry = entry
      return node
    }
    let kept = Set(fresh.map(\.path))

    for gone in old.keys where !kept.contains(gone) { forget(gone) }

    listings[path] = fresh
    isReloading = true
    outline.reloadItem(path == rootPath ? nil : node(forPath: path), reloadChildren: true)
    isReloading = false
    let remembered = expanded

    for child in fresh where child.isFolder && remembered.contains(child.path) && !outline.isItemExpanded(child) { outline.expandItem(child) }

    if isFiltered { expandShown(in: path) }

    selectPending(in: fresh)
    continueReveal()
    scheduleIgnoreRefresh()
  }

  /// Stops following a folder that went away, and everything listed under it.
  private func forget(_ path: String) {
    for listed in Array(listings.keys) where listed == path || listed.hasPrefix(path + "/") {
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

  /// Asks git which items it ignores, shortly after the last change, so a build that writes many files asks once.
  private func scheduleIgnoreRefresh() {
    ignoreRefresh?.cancel()
    ignoreRefresh = Task { [weak self, root] in
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled else { return }

      let result = try? await run(.path("/usr/bin/git"), arguments: ["-C", root.path, "ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory"], output: .string(limit: 1 << 22), error: .discarded)
      guard !Task.isCancelled, let self else { return }

      let found = result?.terminationStatus.isSuccess == true ? ignoredPaths(result?.standardOutput ?? "", root: root) : []
      guard found != ignored else { return }

      ignored = found
      refreshCells()
    }
  }

  private var isFiltered: Bool { scope != .all || matches != nil }

  /// The listed items the tree shows: all of them, or with a filter on, the changed or matching files and the folders holding them.
  private func visible(_ path: String) -> [FileNode] {
    var nodes = listings[path] ?? []

    if scope == .session { nodes = nodes.filter { marked.contains($0.path) } }

    if scope == .uncommitted { nodes = nodes.filter { uncommitted.contains($0.path) } }

    if let matches { nodes = nodes.filter { matches.contains($0.path) } }

    return nodes
  }

  /// Walks the project, git-ignored items included, for names containing `query` shortly after the last keystroke.
  private func find(_ query: String) {
    search?.cancel()
    guard !query.isEmpty else {
      matches = nil
      return reloadFiltered()
    }

    search = Task { [weak self, root, skipped = Self.skippedNames] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }

      let found = await Task.detached { matchingPaths(query, root: root, skipped: skipped) }.value
      guard !Task.isCancelled, let self else { return }

      matches = found
      reloadFiltered()
    }
  }

  private func filter(_ scope: FileScope) {
    guard scope != self.scope else { return }

    self.scope = scope
    gitWatch?.cancel()
    gitWatch = scope == .uncommitted ? watchGit() : nil
    reloadFiltered()
  }

  /// Asks git for the uncommitted files now and after every change in the repository, its `.git` included, so a commit counts. The
  /// status takes no index lock, whose file would set off another change.
  private func watchGit() -> Task<Void, Never> {
    Task { [weak self, root] in
      let git = ["-C", root.path]
      let found = try? await run(.path("/usr/bin/git"), arguments: Arguments(git + ["rev-parse", "--show-toplevel", "--show-prefix"]), output: .string(limit: 1 << 16), error: .discarded)
      let lines = (found?.standardOutput ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
      guard found?.terminationStatus.isSuccess == true, lines.count >= 2 else { return }

      for await _ in treeChanges(in: URL(filePath: lines[0], directoryHint: .isDirectory)) {
        let status = try? await run(.path("/usr/bin/git"), arguments: Arguments(git + ["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "."]), output: .string(limit: 1 << 22), error: .discarded)
        guard !Task.isCancelled, let self else { return }

        let paths = status?.terminationStatus.isSuccess == true ? markedPaths(uncommittedPaths(status?.standardOutput ?? "", prefix: lines[1], root: root), root: root) : []
        guard paths != uncommitted else { continue }

        uncommitted = paths
        reloadFiltered()
      }
    }
  }

  /// Reloads the rows, opening every shown folder while filtered and going back to the remembered folders once the filter is off.
  private func reloadFiltered() {
    isReloading = true
    outline.reloadData()

    if isFiltered {
      expandShown(in: rootPath)
    } else {
      outline.collapseItem(nil, collapseChildren: true)
      expandRemembered(in: rootPath, remembered: expanded)
    }

    isReloading = false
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

  private func refreshCells() {
    guard isViewLoaded else { return }

    for row in 0..<outline.numberOfRows {
      guard let node = node(at: row), let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCell else { continue }

      show(node, in: cell)
    }
  }

  private func show(_ node: FileNode, in cell: FileCell) {
    let dimmed = node.entry.isHidden || node.name.hasPrefix(".") || isIgnored(node.path, in: ignored, root: rootPath)
    cell.show(name: node.name, icon: NSWorkspace.shared.icon(forFile: node.path), dimmed: dimmed, marked: marked.contains(node.path))
  }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { visible(folderPath(of: item)).count }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { visible(folderPath(of: item))[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? FileNode)?.isFolder ?? false }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let node = item as? FileNode else { return nil }

    let cell = outlineView.makeView(withIdentifier: FileCell.identifier, owner: nil) as? FileCell ?? FileCell()
    show(node, in: cell)
    cell.textField?.delegate = self
    return cell
  }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? FileNode)?.name }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }

    watch(node.path)
    guard !isFiltered, !isReloading else { return }

    expanded.insert(node.path)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard let node = notification.userInfo?["NSObject"] as? FileNode, !isFiltered, !isReloading else { return }

    expanded.remove(node.path)
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading else { return }

    let nodes = selectedNodes
    guard nodes.count == 1, let node = nodes.first else { return }

    if quickLook.isShowing { showQuickLook(node) }

    guard !node.isFolder else { return }

    onPreview(node.url)
  }

  @objc private func previewClicked(_ sender: Any?) {
    guard selectedNodes.count == 1, let node = node(at: outline.clickedRow), !node.isFolder else { return }

    onPreview(node.url)
  }

  @objc private func openClicked(_ sender: Any?) {
    guard let node = node(at: outline.clickedRow) else { return }

    if node.isFolder { openItems([node.url]) } else { onOpenTab(node.url) }
  }

  func toggleQuickLook() {
    guard !quickLook.isShowing, let node = selectedNodes.last else { return quickLook.close() }

    showQuickLook(node)
  }

  func showQuickLook(_ node: FileNode) {
    let row = outline.row(forItem: node)
    guard row >= 0 else { return }

    quickLook.show(url: node.url, relativeTo: outline.rect(ofRow: row), of: outline)
  }
}

/// A file row: icon, name, and a dot when Claude changed the file or something inside the folder.
final class FileCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("FileCell")
  private let mark = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: String(localized: .filesEdited)) ?? NSImage())

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")
    name.lineBreakMode = .byTruncatingMiddle
    name.cell?.isScrollable = false
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    mark.symbolConfiguration = .init(pointSize: 6, weight: .regular)
    mark.contentTintColor = .systemOrange
    mark.toolTip = String(localized: .filesEdited)
    mark.setContentHuggingPriority(.required, for: .horizontal)
    imageView = icon
    textField = name

    for view in [icon, name, mark] as [NSView] {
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
      mark.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 4),
      mark.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      mark.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("FileCell is built in code") }

  func show(name: String, icon: NSImage, dimmed: Bool, marked: Bool) {
    guard textField?.currentEditor() == nil else { return }

    textField?.stringValue = name
    textField?.textColor = dimmed ? .tertiaryLabelColor : .labelColor
    imageView?.image = icon
    imageView?.alphaValue = dimmed ? 0.5 : 1
    mark.isHidden = !marked
  }
}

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
