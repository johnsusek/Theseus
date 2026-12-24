import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

/// A folder's row. One object per folder id, so the outline sees the same item across reloads and renames.
final class SidebarFolderItem {
  var folder: SessionFolder

  init(_ folder: SessionFolder) { self.folder = folder }
}

/// A conversation window's sidebar, with folders after Pinned and subsessions under their parent. A plain click or Return opens a
/// single selection. Conversations drag onto another conversation to nest under it, onto a folder to file them, or anywhere outside
/// the folders to take them out of folders and parents.
final class SessionSidebar: NSViewController, SidebarList, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
  private static let sessionType = NSPasteboard.PasteboardType("net.johnsolo.theseus.session")
  private let bookmarks: BookmarkStore
  /// The sort, grouping and filter text the window's conversations list with.
  let commands: SessionListCommands
  var onOpen: (Session) -> Void = { _ in }
  /// A title typed in a row; empty goes back to the CLI's own.
  var onRename: (Session, String) -> Void = { _, _ in }
  /// A folder id and the name typed in its row.
  var onRenameFolder: (String, String) -> Void = { _, _ in }
  /// Sessions dropped on a folder, by its id, or outside the folders, nil.
  var onFile: ([Session], String?) -> Void = { _, _ in }
  /// Sessions dropped on a conversation to nest under it, or nil to take them out of their parents.
  var onNest: ([Session], Session?) -> Void = { _, _ in }
  /// The question each session row had when the outline last asked its height.
  private var questions: [ObjectIdentifier: RowQuestion] = [:]
  /// The session rows that had a status line then.
  private var statusRows: Set<ObjectIdentifier> = []
  /// The session rows that had a progress bar then.
  private var barRows: Set<ObjectIdentifier> = []
  /// The session whose title is being edited in its row; the rows hold still until the edit ends.
  private var renaming: Session?
  /// The id of the folder whose name is being edited in its row.
  private var renamingFolder: String?
  private var folderItems: [String: SidebarFolderItem] = [:]
  /// Folders the user closed, by id; this window's list keeps them closed.
  private var collapsedFolders: Set<String> = []
  /// The sessions being dragged from this list.
  private var dragged: [Session] = []
  private var deferredLayout: (SidebarLayout, SidebarStyle, String)?
  /// The list lost keyboard focus, so rows it held in place may move.
  var onBlur: () -> Void = {}
  weak var commandTarget: AnyObject?
  /// Set before the view loads for a pull-down, whose rows act like a menu's items: selecting one opens nothing, and none drags.
  var isMenu = false
  var table: NSTableView { outline }
  /// The session of the conversation beside the sidebar, which the selection returns to.
  weak var current: Session? {
    // The conversation re-sets this on every refresh; re-selecting each time would scroll the list back while someone browses it.
    didSet { if current !== oldValue, !outline.isFocused { selectCurrent() } }
  }
  private let outline = SidebarOutlineView()
  private var style = SidebarStyle.standard
  /// The outline's effective row size style when the rows were last built.
  private var rowSize = NSTableView.RowSizeStyle.default
  /// The top-level rows: section headers, or sessions when the list has no headers.
  private var rows: [AnyObject] = []
  /// The rows under each header and folder, and the subsessions under each session.
  private var nested: [ObjectIdentifier: [AnyObject]] = [:]
  private var headers: [String: SidebarHeader] = [:]
  /// Parents the user opened, by session id; every other parent stays closed when the rows are rebuilt.
  private var expanded: Set<String> = []
  /// Section titles the user closed; Archive starts closed.
  private var collapsedSections: Set<String> = [String(localized: SidebarSection.archiveTitle)]
  private var isReloading = false
  /// True while the list sets its own selection, which opens nothing; a selection the user makes opens its conversation.
  private var selectsInCode = false
  /// The filter text the rows were last built for. Rows a new filter adds or drops appear at once; others animate.
  private var builtQuery = ""
  /// The bookmarks the cells last showed.
  private var shownBookmarks: [ItemLink] = []

  private var selectedSessions: [Session] { outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? Session } }
  /// The sessions with a row on screen, leaving out closed sections, folders and parents.
  var shownSessions: [Session] { (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? Session } }

  var commandSelection: [Session]? {
    let selected = selectedSessions
    return outline.isFocused || selected.count > 1 ? selected : nil
  }

  /// The one folder selected while the list has the keyboard, which Rename Folder and Delete Folder act on.
  var selectedFolder: SessionFolder? {
    guard outline.isFocused, outline.numberOfSelectedRows == 1 else { return nil }

    return (outline.item(atRow: outline.selectedRow) as? SidebarFolderItem)?.folder
  }

  init(bookmarks: BookmarkStore, commands: SessionListCommands) {
    self.bookmarks = bookmarks
    self.commands = commands
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SessionSidebar is built in code") }

  /// The window lays the rows out again when the text changes.
  var query: String {
    get { commands.query }
    set { commands.query = newValue }
  }

  var barContent: FilterBarContent? { FilterBarContent(new: (String(localized: .Shared.conversationNew), #selector(ProjectWindowController.newConversation(_:)), nil), sortMenu: commands.sortMenu) { [commands] in (commands.filterMenu, commands.filter.isOn) } }

  func focus() { view.window?.makeFirstResponder(outline) }

  /// The window lays the rows out while the list shows, so showing it starts nothing here.
  func activate(_ activation: SidebarActivation) {}

  override func loadView() {
    outline.configureSidebar(column: "session", for: self, label: String(localized: SidebarSection.sessionsTitle))
    outline.backgroundColor = .clear
    // Its effective style follows the sidebar size in System Settings; the delegate sets each row's height.
    outline.rowSizeStyle = .default
    outline.allowsEmptySelection = true
    outline.allowsMultipleSelection = true
    outline.target = self

    // A pull-down picks rows itself.
    if !isMenu { outline.onClickSelected = { [unowned self] in openSelection() } }

    // Return on a folder edits its name, as in Finder.
    outline.onReturn = { [unowned self] in
      guard let folder = selectedFolder else { return openSelection() }

      if !beginRename(folder) { NSSound.beep() }
    }
    outline.onResign = { [weak self] in
      guard let self, !outline.isFocused else { return }

      onBlur()
      if outline.numberOfSelectedRows <= 1 { selectCurrent() }
    }
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    outline.registerForDraggedTypes([Self.sessionType])
    outline.setDraggingSourceOperationMask(.move, forLocal: true)

    let scroll = outline.sidebarScrollView()
    view = scroll
    outline.reloadData()
    expand(rows)
    selectCurrent()
    // Cells read their bookmark as the outline makes them, so a bookmark change refreshes the cells made already. Refreshing reads
    // the sessions too; comparing the bookmarks keeps a session's change from refreshing the cells again here.
    keepCurrent(self) { sidebar in
      let bookmarks = sidebar.bookmarks.bookmarks
      guard bookmarks != sidebar.shownBookmarks else { return }

      sidebar.shownBookmarks = bookmarks
      sidebar.refreshCells(style: sidebar.style, size: sidebar.rowSize)
    }
  }

  /// Rebuilds rows when the outline or style changes; otherwise it refreshes visible cells in place.
  func show(_ layout: SidebarLayout, style: SidebarStyle, query: String) {
    guard renaming == nil, renamingFolder == nil else {
      deferredLayout = (layout, style, query)
      return
    }

    deferredLayout = nil
    var rows: [AnyObject] = []
    var nested: [ObjectIdentifier: [AnyObject]] = layout.children.mapValues { $0 }
    var folderRows: [AnyObject] = []
    let foldersHeader = header(String(localized: SidebarSection.foldersTitle))

    for section in layout.sections {
      if let folder = section.folder {
        let item = folderItems[folder.id] ?? SidebarFolderItem(folder)
        item.folder = folder
        folderItems[folder.id] = item
        if !section.sessions.isEmpty { nested[ObjectIdentifier(item)] = section.sessions }
        if folderRows.isEmpty { rows.append(foldersHeader) }
        folderRows.append(item)
        continue
      }

      guard let title = section.title else {
        rows += section.sessions as [AnyObject]
        continue
      }

      let sectionHeader = header(title)
      nested[ObjectIdentifier(sectionHeader)] = section.sessions
      rows.append(sectionHeader)
    }

    if !folderRows.isEmpty { nested[ObjectIdentifier(foldersHeader)] = folderRows }

    let size = outline.effectiveRowSizeStyle
    let unchanged = style == self.style && size == rowSize && rows.map(ObjectIdentifier.init) == self.rows.map(ObjectIdentifier.init)
      && nested.mapValues { $0.map(ObjectIdentifier.init) } == self.nested.mapValues { $0.map(ObjectIdentifier.init) }

    guard !unchanged else {
      refreshCells(style: style, size: size)
      return noteRowHeights()
    }

    defer { noteRowHeights() }

    let selected = Set(selectedSessions.map(\.id))
    let selectedFolders = Set(outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? SidebarFolderItem)?.folder.id })
    let animates = !self.rows.isEmpty && style == self.style && size == rowSize && query == builtQuery
    let oldRows = self.rows
    let oldNested = self.nested
    let newNested = nested
    self.style = style
    rowSize = size
    builtQuery = query
    outline.titleLine = (SidebarCell.top(style, size), SidebarCell.lineHeight(style, size))
    outline.gridStyleMask = style.responseLines > 0 ? .solidHorizontalGridLineMask : []
    isReloading = true

    if animates {
      outline.animateChildren(of: nil, oldChildren: { $0.map { oldNested[ObjectIdentifier($0)] ?? [] } ?? oldRows }, newChildren: { $0.map { newNested[ObjectIdentifier($0)] ?? [] } ?? rows }) {
        self.rows = rows
        self.nested = newNested
      }
      refreshCells(style: style, size: size)
    } else {
      self.rows = rows
      self.nested = newNested
      outline.reloadData()
    }

    expand(rows)
    isReloading = false

    guard !selected.isEmpty || !selectedFolders.isEmpty else { return selectCurrent() }

    let visibleSelection = IndexSet((0..<outline.numberOfRows).filter { row in
      let item = outline.item(atRow: row)
      if let folder = item as? SidebarFolderItem { return selectedFolders.contains(folder.folder.id) }

      return (item as? Session).map { selected.contains($0.id) } ?? false
    })

    guard !visibleSelection.isEmpty else { return selectCurrent() }

    selectsInCode = true
    outline.selectRowIndexes(visibleSelection, byExtendingSelection: false)
    selectsInCode = false
  }

  /// The header row for `title`, the same object on every rebuild.
  private func header(_ title: String) -> SidebarHeader {
    if let header = headers[title] { return header }

    let header = SidebarHeader(title)
    headers[title] = header
    return header
  }

  /// Shows the visible sessions' current state, and folders' names, in their cells.
  private func refreshCells(style: SidebarStyle, size: NSTableView.RowSizeStyle) {
    for row in 0..<outline.numberOfRows {
      let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false)

      if let folder = outline.item(atRow: row) as? SidebarFolderItem { (cell as? SidebarRowCell)?.show(title: folder.folder.name) }

      guard let session = outline.item(atRow: row) as? Session else { continue }

      (cell as? SidebarCell)?.show(session, style: style, size: size, isBookmarked: bookmarks.isBookmarked(.conversation(session)))
    }
  }

  /// Opens every header and folder among `items` except the ones the user closed, and the conversations the user opened.
  private func expand(_ items: [AnyObject]) {
    for item in items {
      guard let shown = nested[ObjectIdentifier(item)] else { continue }

      if let session = item as? Session, !expanded.contains(session.id) { continue }

      if let header = item as? SidebarHeader, collapsedSections.contains(header.title) { continue }

      if let folder = item as? SidebarFolderItem, collapsedFolders.contains(folder.folder.id) { continue }

      outline.expandItem(item)
      expand(shown)
    }
  }

  func selectCurrent() {
    guard isViewLoaded else { return }

    selectsInCode = true
    defer { selectsInCode = false }

    guard let current else { return outline.deselectAll(nil) }

    var ancestors: [Session] = []
    var ancestor = current.parent

    while let parent = ancestor {
      ancestors.insert(parent, at: 0)
      ancestor = parent.parent
    }

    for parent in ancestors { outline.expandItem(parent) }

    let row = outline.row(forItem: current)

    guard row >= 0 else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([row], byExtendingSelection: false)
    outline.scrollRowToVisible(row)
  }

  /// Edits `session`'s title in its row, opening its parents first; false when the list doesn't show it.
  func beginRename(_ session: Session) -> Bool {
    var ancestor = session.parent

    while let parent = ancestor {
      outline.expandItem(parent)
      ancestor = parent.parent
    }

    let row = outline.row(forItem: session)

    guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCell else { return false }

    outline.scrollRowToVisible(row)
    cell.title.delegate = self
    cell.isRenaming = true

    guard view.window?.makeFirstResponder(cell.title) == true else {
      cell.isRenaming = false
      return false
    }

    renaming = session
    cell.title.currentEditor()?.selectAll(nil)
    return true
  }

  /// Edits the folder's name in its row, opening the Folders section first; false when the list doesn't show it.
  func beginRename(_ folder: SessionFolder) -> Bool {
    outline.expandItem(header(String(localized: SidebarSection.foldersTitle)))

    guard let item = folderItems[folder.id] else { return false }

    let row = outline.row(forItem: item)

    guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarRowCell else { return false }

    outline.scrollRowToVisible(row)
    cell.title.delegate = self
    cell.isRenaming = true

    guard view.window?.makeFirstResponder(cell.title) == true else {
      cell.isRenaming = false
      return false
    }

    renamingFolder = folder.id
    cell.title.currentEditor()?.selectAll(nil)
    return true
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    guard let field = notification.object as? NSTextField else { return }

    let session = renaming
    let folderId = renamingFolder
    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let row = outline.row(for: field)
    renaming = nil
    renamingFolder = nil

    // Return or Escape leaves the keyboard in the list; a click elsewhere keeps it where it went.
    if let window = view.window, window.firstResponder === field || (window.firstResponder as? NSText)?.delegate === field { window.makeFirstResponder(outline) }

    // Configuring the row again ends its renaming look; it comes after the keyboard moves, because it can replace the field.
    if row >= 0 { outline.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0)) }

    if let session, title != session.rowTitle { onRename(session, title) }

    if let folderId, !title.isEmpty, title != folderItems[folderId]?.folder.name { onRenameFolder(folderId, title) }

    if let (layout, style, query) = deferredLayout { show(layout, style: style, query: query) }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(cancelOperation(_:)), renaming != nil || renamingFolder != nil else { return false }

    renaming = nil
    renamingFolder = nil
    view.window?.makeFirstResponder(outline)
    return true
  }

  func openSelection() {
    guard outline.numberOfSelectedRows == 1, let session = selectedSessions.first else { return }

    onOpen(session)

    // A session open in another window comes forward there; this list goes back to its own session.
    if session !== current { selectCurrent() }
  }

  /// Take a snapshot for the menu because sidebar updates can move rows while it is open.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let row = outline.clickedRow
    let host = commandTarget as? ProjectWindowController

    if let folder = (row >= 0 ? outline.item(atRow: row) : nil) as? SidebarFolderItem {
      for (title, action, target) in [
        (String(localized: .Shared.conversationNew), #selector(ProjectWindowController.newConversation(_:)), host),
        (String(localized: .menuConversationRename), #selector(SessionCommands.renameFolder(_:)), host?.sessionCommands),
        (String(localized: .sidebarFolderDelete), #selector(SessionCommands.deleteFolder(_:)), host?.sessionCommands)
      ] as [(String, Selector, AnyObject?)] {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = target
        item.representedObject = folder.folder
      }

      return
    }

    guard row >= 0, let session = outline.item(atRow: row) as? Session else {
      menu.addItem(withTitle: String(localized: .menuProjectNewFolder), action: #selector(SessionCommands.newSessionFolder(_:)), keyEquivalent: "").target = host?.sessionCommands
      return
    }

    menu.items = host?.sessionCommands.conversationMenuItems(outline.isRowSelected(row) ? selectedSessions : [session]) ?? []
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return rows.count }

    return nested[ObjectIdentifier(item as AnyObject)]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let item else { return rows[index] }

    return nested[ObjectIdentifier(item as AnyObject), default: []][index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
    nested[ObjectIdentifier(item as AnyObject)] != nil
  }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { SidebarRowView(isMenu: isMenu) }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { outlineView.item(atRow: $0) is Session || outlineView.item(atRow: $0) is SidebarFolderItem })
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    if item is SidebarFolderItem { return sidebarMetrics(rowSize).rowHeight }

    guard let session = item as? Session else { return SidebarHeaderCell.height }

    let id = ObjectIdentifier(session)
    let question = session.rowQuestion
    let hasStatus = hasStatusLine(session)
    let hasBar = SidebarCell.hasBar(session)
    questions[id] = question

    if hasStatus {
      statusRows.insert(id)
    } else {
      statusRows.remove(id)
    }

    if hasBar {
      barRows.insert(id)
    } else {
      barRows.remove(id)
    }

    return SidebarCell.height(style, rowSize, question: question, hasStatus: hasStatus, hasBar: hasBar)
  }

  private func hasStatusLine(_ session: Session) -> Bool { style.hasStatusLine && !session.statusLine().isEmpty }

  /// Gives new heights to the rows whose question, status line or progress bar came, went or changed since their height was last given.
  private func noteRowHeights() {
    let rows = IndexSet((0..<outline.numberOfRows).filter { row in
      guard let session = outline.item(atRow: row) as? Session else { return false }

      let id = ObjectIdentifier(session)
      return session.rowQuestion != questions[id] || hasStatusLine(session) != statusRows.contains(id) || SidebarCell.hasBar(session) != barRows.contains(id)
    })

    if !rows.isEmpty { outline.noteHeightOfRows(withIndexesChanged: rows) }
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader { return outlineView.headerCell(header.title) }

    if let folder = item as? SidebarFolderItem {
      let cell = outlineView.folderCell(folder.folder)
      cell.isRenaming = renamingFolder == folder.folder.id
      return cell
    }

    guard let session = item as? Session else { return nil }

    let cell = outlineView.makeView(withIdentifier: SidebarCell.identifier, owner: nil) as? SidebarCell ?? SidebarCell()
    cell.show(session, style: style, size: rowSize, isBookmarked: bookmarks.isBookmarked(.conversation(session)))
    cell.isRenaming = renaming === session
    cell.onBarChange = { [weak self] in self?.noteRowHeights() }
    return cell
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading, !selectsInCode, !isMenu else { return }

    openSelection()
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]
    if let session = item as? Session { expanded.insert(session.id) }
    if let header = item as? SidebarHeader { collapsedSections.remove(header.title) }
    if let folder = item as? SidebarFolderItem { collapsedFolders.remove(folder.folder.id) }
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]
    if let session = item as? Session { expanded.remove(session.id) }
    if let header = item as? SidebarHeader { collapsedSections.insert(header.title) }
    if let folder = item as? SidebarFolderItem { collapsedFolders.insert(folder.folder.id) }
  }

  // MARK: Dragging into folders and under conversations

  /// Subagents keep their caller, and a subsession the Claude app started keeps its parent, so neither drags.
  func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
    guard !isMenu, let session = item as? Session, session.agent == nil, session.desktop?.parentId == nil else { return nil }

    let writer = NSPasteboardItem()
    writer.setString(session.id, forType: Self.sessionType)
    return writer
  }

  func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
    dragged = draggedItems.compactMap { $0 as? Session }
  }

  func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    dragged = []
  }

  /// A drop on a conversation's row nests under it. Any other drop in a folder, on its row or among its sessions, lands on the folder;
  /// anywhere else takes sessions out of folders and parents.
  func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
    guard info.draggingSource as? NSOutlineView === outline, !dragged.isEmpty else { return [] }

    if let parent = item as? Session, index == NSOutlineViewDropOnItemIndex { return canNest(under: parent) ? .move : [] }

    var target = item as AnyObject?

    while let row = target, !(row is SidebarFolderItem) { target = outline.parent(forItem: row) as AnyObject? }

    let folder = target as? SidebarFolderItem

    guard dragged.contains(where: { $0.parent != nil || $0.folderId != folder?.folder.id }) else { return [] }

    outline.setDropItem(folder, dropChildIndex: NSOutlineViewDropOnItemIndex)
    return .move
  }

  /// Agents take no children, and no conversation nests under itself or its own subsessions.
  private func canNest(under parent: Session) -> Bool {
    guard parent.agent == nil, dragged.contains(where: { $0.parent !== parent }) else { return false }

    var ancestor: Session? = parent

    while let row = ancestor {
      if dragged.contains(where: { $0 === row }) { return false }

      ancestor = row.parent
    }

    return true
  }

  func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
    if let parent = item as? Session {
      expanded.insert(parent.id)
      onNest(dragged, parent)
      return true
    }

    onNest(dragged.filter { $0.parent != nil }, nil)
    onFile(dragged, (item as? SidebarFolderItem)?.folder.id)
    return true
  }
}

/// The sidebar's outline handles Return and places the disclosure triangle on the row's title line.
private final class SidebarOutlineView: SidebarListOutline {
  var onResign: () -> Void = {}
  /// Where a session row's title line starts below the row's top, and its height.
  var titleLine: (top: Double, height: Double) = (0, 0)

  var isFocused: Bool { window?.firstResponder === self }

  // A row's separator depends on the row below it, which inserts, removes, expands and collapses change.
  override func endUpdates() {
    super.endUpdates()
    redrawSeparators()
  }

  override func reloadData() {
    super.reloadData()
    redrawSeparators()
  }

  override func expandItem(_ item: Any?, expandChildren: Bool) {
    super.expandItem(item, expandChildren: expandChildren)
    redrawSeparators()
  }

  override func collapseItem(_ item: Any?, collapseChildren: Bool) {
    super.collapseItem(item, collapseChildren: collapseChildren)
    redrawSeparators()
  }

  private func redrawSeparators() { enumerateAvailableRowViews { rowView, _ in rowView.needsDisplay = true } }

  override func selectAll(_ sender: Any?) {
    let sessions = IndexSet((0..<numberOfRows).filter { item(atRow: $0) is Session })
    selectRowIndexes(sessions, byExtendingSelection: false)
  }

  override func resignFirstResponder() -> Bool {
    let resigned = super.resignFirstResponder()

    if resigned { Task { @MainActor in onResign() } }

    return resigned
  }

  override func frameOfOutlineCell(atRow row: Int) -> NSRect {
    var frame = super.frameOfOutlineCell(atRow: row)

    guard !frame.isEmpty, item(atRow: row) is Session else { return frame }

    frame.origin.y = rect(ofRow: row).minY + titleLine.top + (titleLine.height - frame.height) / 2
    return frame
  }
}

/// A sidebar row that draws its separator only between two conversations, so a folder, like a section header, has none above or below.
/// A pull-down's row is highlighted as `MenuRowView` is.
private final class SidebarRowView: NSTableRowView {
  private let isMenu: Bool

  override var isEmphasized: Bool {
    get { isMenu || super.isEmphasized }
    set { super.isEmphasized = newValue }
  }

  init(isMenu: Bool) {
    self.isMenu = isMenu
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarRowView is built in code") }

  override func drawSeparator(in dirtyRect: NSRect) {
    guard let outline = superview as? NSOutlineView else { return }

    let row = outline.row(for: self)

    guard row >= 0, row + 1 < outline.numberOfRows, outline.item(atRow: row) is Session, outline.item(atRow: row + 1) is Session else { return }

    super.drawSeparator(in: dirtyRect)
  }
}
