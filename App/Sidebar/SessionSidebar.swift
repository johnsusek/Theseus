import AppKit
import ClaudeWorkspace
import QuartzCore
import TheseusCore

/// A sidebar section's header row. One object per key (the title, after its project's path in a window's sidebar), so the outline
/// view sees the same item across reloads and closing a section in one project leaves the others open.
private final class SidebarHeader {
  let title: String
  let key: String

  init(_ title: String, key: String) {
    self.title = title
    self.key = key
  }
}

/// A project's row in a window's sidebar, over its sections and conversations. One object per project path, kept across reloads.
private final class SidebarProjectRow {
  let path: String
  var entry: ProjectEntry

  init(_ entry: ProjectEntry) {
    path = entry.path.standardizedFileURL.path
    self.entry = entry
  }
}

/// A project a window's sidebar lists: its row and its root sessions.
struct SidebarProject {
  let entry: ProjectEntry
  let roots: [Session]
}

/// What a project row's context menu or + button asks the window to do, besides Reveal in Finder, which the sidebar does itself.
enum ProjectRowCommand: Int {
  case newConversation, moveToNewWindow, close
}

/// A conversation window's sidebar, with subsessions under their parent. A window's sidebar nests the conversations under a row per
/// project; the sessions popover lists one project's flat. A plain click or Return opens a single selection.
final class SessionSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
  /// Posted when the listed sessions change.
  static let listChanged = Notification.Name("SessionSidebarListChanged")
  private static let projectRowType = NSPasteboard.PasteboardType("net.johnsolo.theseus.project-row")
  var onOpen: (Session) -> Void = { _ in }
  /// A title typed in a row; empty goes back to the CLI's own.
  var onRename: (Session, String) -> Void = { _, _ in }
  var onProjectCommand: (ProjectRowCommand, URL) -> Void = { _, _ in }
  /// A project row dragged before another's, or to the end when that is nil.
  var onMoveProject: (_ moved: URL, _ before: URL?) -> Void = { _, _ in }
  /// Runs after a project row opens or closes.
  var onCollapseProjects: () -> Void = {}
  /// The paths of the project rows that are closed. New projects start open.
  var collapsedProjects: Set<String> = []
  /// The session whose title is being edited in its row; the rows hold still until the edit ends.
  private var renaming: Session?
  /// The style of the latest `show`, which a rename ending applies.
  private var requestedStyle = SidebarStyle()
  /// The list lost keyboard focus, so rows it held in place may move.
  var onBlur: () -> Void = {}
  weak var commandTarget: AnyObject?
  /// The session of the conversation beside the sidebar, which the selection returns to. A new one opens the rows holding it.
  weak var current: Session? {
    // The conversation re-sets this on every refresh; re-selecting each time would scroll the list back while someone browses it.
    didSet {
      guard current !== oldValue else { return }

      revealsCurrent = true
      if !outline.isFocused { selectCurrent() }
    }
  }
  /// The conversation on screen changed and its row has not been opened since, as at launch before the rows are built.
  private var revealsCurrent = false
  private let outline = SidebarOutlineView()
  private var style = SidebarStyle()
  /// The outline's effective row size style when the rows were last built.
  private var rowSize = NSTableView.RowSizeStyle.default
  private var roots: [Session] = []
  /// The projects a window's sidebar lists, nil for a flat list of `roots`.
  private var projects: [SidebarProject]?
  /// Text from the filter field; only sessions whose title or last prompt contains it list.
  var query = "" {
    didSet { if query != oldValue { rebuild(style) } }
  }
  /// The top-level rows: project rows, else section headers, or sessions when the list has no headers.
  private var rows: [AnyObject] = []
  /// The rows under each project and header, and the subsessions under each session.
  private var nested: [ObjectIdentifier: [AnyObject]] = [:]
  private var headers: [String: SidebarHeader] = [:]
  private var projectRows: [String: SidebarProjectRow] = [:]
  /// Parents the user closed, by session id; every other parent opens when the rows are rebuilt.
  private var collapsed: Set<String> = []
  /// Section keys the user closed.
  private var collapsedSections: Set<String> = []
  private var isReloading = false
  /// The filter text the rows were last built for. Rows a new filter adds or drops appear at once; others animate.
  private var builtQuery = ""
  /// Set before the view loads for a popover whose rows act like a menu's items.
  var isMenu = false
  private var pointer: PointerSelection?

  /// The listed sessions in sidebar order, each followed by its subsessions, collapsed or not.
  var listedSessions: [Session] {
    func flatten(_ items: [AnyObject]) -> [Session] {
      items.flatMap { item in ((item as? Session).map { [$0] } ?? []) + flatten(nested[ObjectIdentifier(item)] ?? []) }
    }

    return flatten(rows)
  }

  private var selectedSessions: [Session] { outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? Session } }

  var commandSelection: [Session]? {
    let selected = selectedSessions
    return outline.isFocused || selected.count > 1 ? selected : nil
  }

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session"))
    column.resizingMask = .autoresizingMask
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.style = .sourceList
    // Its effective style follows the sidebar size in System Settings; the delegate sets each row's height.
    outline.rowSizeStyle = .default
    outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    outline.allowsEmptySelection = true
    outline.allowsMultipleSelection = true
    outline.dataSource = self
    outline.delegate = self
    outline.target = self
    outline.action = #selector(clickRow(_:))
    outline.onReturn = { [unowned self] in openSelection() }
    outline.onResign = { [unowned self] in
      guard !outline.isFocused else { return }

      onBlur()
      if outline.numberOfSelectedRows <= 1 { selectCurrent() }
    }
    outline.setAccessibilityLabel(String(localized: .sidebarSessions))
    outline.menu = NSMenu()
    outline.menu?.delegate = self

    if isMenu {
      pointer = PointerSelection(outline) { [unowned self] row in
        if outline.item(atRow: row) is Session { outline.selectRowIndexes([row], byExtendingSelection: false) }
      }
    } else {
      outline.registerForDraggedTypes([Self.projectRowType])
      outline.draggingDestinationFeedbackStyle = .gap
      outline.setDraggingSourceOperationMask(.move, forLocal: true)
    }

    let scroll = NSScrollView()
    scroll.documentView = outline
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = scroll
  }

  /// Lists `roots` and their subsessions in `style`, flat, as the sessions popover does.
  func show(_ roots: [Session], style: SidebarStyle) {
    self.roots = roots
    projects = nil
    rebuild(style)
  }

  /// Lists each project's row with its conversations under it in `style`.
  func show(projects: [SidebarProject], style: SidebarStyle) {
    self.projects = projects
    rebuild(style)
  }

  /// The rows of `layout`'s sections: a header per titled section over its sessions, keyed after `key`, or the sessions alone.
  private func sectionRows(_ layout: SidebarLayout, key: String, into nested: inout [ObjectIdentifier: [AnyObject]]) -> [AnyObject] {
    var items: [AnyObject] = []

    for section in layout.sections {
      guard let title = section.title else {
        items += section.sessions as [AnyObject]
        continue
      }

      let header = headers[key + title] ?? SidebarHeader(title, key: key + title)
      headers[header.key] = header
      nested[ObjectIdentifier(header)] = section.sessions
      items.append(header)
    }

    return items
  }

  /// Rebuilds the rows only when the list or the style changes; otherwise the visible cells refresh in place. While the list has focus
  /// its selection stays where the arrows put it.
  private func rebuild(_ style: SidebarStyle) {
    requestedStyle = style

    guard renaming == nil else { return }

    let topics: (([Session]) -> [String: String])? = GeneralSettings.shared.usesClaudeHelpers ? { SidebarTopics.shared.topics(for: $0) } : nil
    var rows: [AnyObject] = []
    var nested: [ObjectIdentifier: [AnyObject]] = [:]

    if let projects {
      let entries = Dictionary(projects.map { ($0.entry.path.standardizedFileURL.path, $0.entry) }) { first, _ in first }

      for listed in projectLayouts(projects.map { ($0.entry.path, $0.roots) }, style: style, query: query, now: .now, topics: topics) {
        let path = listed.project.standardizedFileURL.path
        guard let entry = entries[path] else { continue }

        let row = projectRows[path] ?? SidebarProjectRow(entry)
        row.entry = entry
        projectRows[path] = row
        nested.merge(listed.layout.children.mapValues { $0 as [AnyObject] }) { first, _ in first }
        nested[ObjectIdentifier(row)] = sectionRows(listed.layout, key: path + "\n", into: &nested)
        rows.append(row)
      }
    } else {
      let layout = sidebarLayout(roots, style: style, query: query, now: .now, topics: topics)
      nested = layout.children.mapValues { $0 as [AnyObject] }
      rows = sectionRows(layout, key: "", into: &nested)
    }

    let size = outline.effectiveRowSizeStyle
    let unchanged = style == self.style && size == rowSize && rows.map(ObjectIdentifier.init) == self.rows.map(ObjectIdentifier.init)
      && nested.mapValues { $0.map(ObjectIdentifier.init) } == self.nested.mapValues { $0.map(ObjectIdentifier.init) }

    guard !unchanged else { return refreshCells(style: style, size: size) }

    let selected = Set(selectedSessions.map(\.id))
    // The row animation mixes up the rows under a project row that moves, so a new order of projects reloads instead.
    let projectOrder = { (items: [AnyObject]) in items.compactMap { $0 as? SidebarProjectRow }.map(\.path) }
    let kept = Set(projectOrder(self.rows))
    let reordered = projectOrder(rows).filter(kept.contains) != projectOrder(self.rows).filter(Set(projectOrder(rows)).contains)
    let animates = !self.rows.isEmpty && style == self.style && size == rowSize && query == builtQuery && !reordered
    let oldRows = self.rows
    let oldNested = self.nested
    let newNested = nested
    self.style = style
    rowSize = size
    builtQuery = query
    outline.titleLine = (SidebarCell.top(style, size), SidebarCell.lineHeight(style, size))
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
    NotificationCenter.default.post(name: Self.listChanged, object: self)

    guard !selected.isEmpty else { return selectCurrent() }

    let visibleSelection = IndexSet((0..<outline.numberOfRows).filter { row in
      (outline.item(atRow: row) as? Session).map { selected.contains($0.id) } ?? false
    })

    guard !visibleSelection.isEmpty else { return selectCurrent() }

    outline.selectRowIndexes(visibleSelection, byExtendingSelection: false)
  }

  /// Shows the visible sessions' and projects' current state in their cells and fixes the heights of rows whose text changed.
  private func refreshCells(style: SidebarStyle, size: NSTableView.RowSizeStyle) {
    var resized = IndexSet()

    for row in 0..<outline.numberOfRows {
      let item = outline.item(atRow: row)

      if let project = item as? SidebarProjectRow {
        (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? ProjectCell).map { showProject(project, in: $0) }
        continue
      }

      guard let session = item as? Session else { continue }

      if outline.rect(ofRow: row).height - outline.intercellSpacing.height != SidebarCell.height(style, size, session) { resized.insert(row) }

      (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell)?.show(session, style: style, size: size)
    }

    if !resized.isEmpty { outline.noteHeightOfRows(withIndexesChanged: resized) }
  }

  /// A project row shows its status strip only while it is closed; open, its conversations carry their own marks.
  private func showProject(_ project: SidebarProjectRow, in cell: ProjectCell) {
    cell.show(project.entry, isCurrent: nil, showsMarks: !outline.isItemExpanded(project))
    cell.onNew = { [unowned self] in onProjectCommand(.newConversation, URL(filePath: project.path, directoryHint: .isDirectory)) }
  }

  /// Opens every project, header and parent among `items` and below them, except the ones the user closed.
  private func expand(_ items: [AnyObject]) {
    for item in items {
      guard let shown = nested[ObjectIdentifier(item)], !shown.isEmpty else { continue }

      if let session = item as? Session, collapsed.contains(session.id) { continue }

      if let header = item as? SidebarHeader, collapsedSections.contains(header.key) { continue }

      if let project = item as? SidebarProjectRow, collapsedProjects.contains(project.path) { continue }

      outline.expandItem(item)
      expand(shown)
    }
  }

  /// The project row and section header that hold `root`, outermost first.
  private func containers(of root: Session) -> [AnyObject] {
    for row in rows {
      let children = nested[ObjectIdentifier(row)] ?? []

      if children.contains(where: { $0 === root }) { return [row] }

      if let header = children.first(where: { nested[ObjectIdentifier($0)]?.contains { $0 === root } == true }) { return [row, header] }
    }

    return []
  }

  /// Opens the rows holding `session`: its project, its section and its parents.
  private func open(around session: Session) {
    var ancestors: [AnyObject] = []
    var root = session

    while let parent = root.parent {
      ancestors.insert(parent, at: 0)
      root = parent
    }

    for item in containers(of: root) + ancestors { outline.expandItem(item) }
  }

  /// Selects the conversation on screen. A newly shown one opens the closed project or section holding it; after that, rows the
  /// user closes stay closed.
  func selectCurrent() {
    guard isViewLoaded else { return }

    guard let current else { return outline.deselectAll(nil) }

    if revealsCurrent {
      open(around: current)
      revealsCurrent = outline.row(forItem: current) < 0
    } else {
      var ancestor = current.parent

      while let parent = ancestor {
        outline.expandItem(parent)
        ancestor = parent.parent
      }
    }

    let row = outline.row(forItem: current)

    guard row >= 0 else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([row], byExtendingSelection: false)
    outline.scrollRowToVisible(row)
  }

  /// Edits `session`'s title in its row, opening the rows holding it first; false when the list doesn't show it.
  func beginRename(_ session: Session) -> Bool {
    open(around: session)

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

  func controlTextDidEndEditing(_ notification: Notification) {
    guard let field = notification.object as? NSTextField, let cell = field.superview as? SidebarCell else { return }

    let session = renaming
    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    renaming = nil
    cell.isRenaming = false

    // Return or Escape leaves the keyboard in the list; a click elsewhere keeps it where it went.
    if let window = view.window, window.firstResponder === field || (window.firstResponder as? NSText)?.delegate === field { window.makeFirstResponder(outline) }

    if let session, title != session.rowTitle { onRename(session, title) }

    rebuild(requestedStyle)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(cancelOperation(_:)), renaming != nil else { return false }

    renaming = nil
    view.window?.makeFirstResponder(outline)
    return true
  }

  /// A click on a project row opens or closes it, except on its disclosure triangle or + button, which do their own.
  @objc private func clickRow(_ sender: Any?) {
    let event = NSApp.currentEvent
    let modifiers = event?.modifierFlags ?? []
    let row = outline.clickedRow

    if row >= 0, let project = outline.item(atRow: row) as? SidebarProjectRow, let event, let holder = outline.superview {
      let point = outline.convert(event.locationInWindow, from: nil)

      guard !outline.frameOfOutlineCell(atRow: row).contains(point), !(outline.hitTest(holder.convert(event.locationInWindow, from: nil)) is NSButton) else { return }

      return outline.isItemExpanded(project) ? outline.collapseItem(project) : outline.expandItem(project)
    }

    guard modifiers.isDisjoint(with: [.command, .shift, .control]), row >= 0, outline.isRowSelected(row) else { return }

    openSelection()
  }

  /// Moves the selection to the session row `step` rows away, for arrows typed in a filter field.
  func moveSelection(by step: Int) {
    let rows = (0..<outline.numberOfRows).filter { outline.item(atRow: $0) is Session }

    guard let first = rows.first, let last = rows.last else { return }

    let index = rows.firstIndex(of: outline.selectedRow).map { $0 + step }
    let row = index.map { rows[min(max($0, 0), rows.count - 1)] } ?? (step > 0 ? first : last)
    outline.selectRowIndexes([row], byExtendingSelection: false)
    outline.scrollRowToVisible(row)
  }

  /// Lets a drag from the button that opened this list's popover pick a session on release.
  func trackPress() {
    trackMenuPress(in: outline, select: { row in
      if outline.item(atRow: row) is Session { outline.selectRowIndexes([row], byExtendingSelection: false) }
    }, open: openSelection)
  }

  /// The height of every row, for a popover that fits them.
  var rowsHeight: Double { outline.numberOfRows == 0 ? 0 : outline.rect(ofRow: outline.numberOfRows - 1).maxY }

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

    if row >= 0, let project = outline.item(atRow: row) as? SidebarProjectRow { return addProjectItems(to: menu, for: project) }

    guard row >= 0, let session = outline.item(atRow: row) as? Session else { return }

    let selected = outline.isRowSelected(row) ? selectedSessions : [session]
    let openItem = menu.addItem(withTitle: String(localized: .menuConversationOpenInNewWindow), action: #selector(ProjectWindowController.openInNewWindow(_:)), keyEquivalent: "")
    openItem.target = commandTarget
    openItem.representedObject = selected
    menu.addItem(.separator())

    for (title, action) in [
      (String(localized: .menuConversationMarkAsRead), #selector(ProjectWindowController.markSessionsRead(_:))),
      (String(localized: .menuConversationPin), #selector(ProjectWindowController.togglePinned(_:))),
      (String(localized: .menuConversationRename), #selector(ProjectWindowController.renameSession(_:))),
      (String(localized: .menuConversationArchive), #selector(ProjectWindowController.toggleArchived(_:)))
    ] {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.target = commandTarget
      item.representedObject = selected
    }

    if areScratch(selected) {
      menu.addItem(.separator())

      for (title, action) in [
        (String(localized: .changesReveal), #selector(ProjectWindowController.revealSessionFolder(_:))),
        (String(localized: .menuConversationMoveToFolder), #selector(ProjectWindowController.moveToFolder(_:)))
      ] {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = commandTarget
        item.representedObject = selected
      }
    }

    guard selected.contains(where: { $0.agent != nil }) else { return }

    menu.addItem(.separator())
    let stop = menu.addItem(withTitle: String(localized: .agentsStop), action: #selector(ProjectWindowController.stopAgents(_:)), keyEquivalent: "")
    stop.target = commandTarget
    stop.representedObject = selected
  }

  private func addProjectItems(to menu: NSMenu, for project: SidebarProjectRow) {
    let folder = URL(filePath: project.path, directoryHint: .isDirectory)

    for (title, command) in [(String(localized: .conversationNew), ProjectRowCommand.newConversation), (String(localized: .projectMoveToNewWindow), .moveToNewWindow), (String(localized: .menuFileCloseProject), .close)] {
      let item = menu.addItem(withTitle: title, action: #selector(runProjectCommand(_:)), keyEquivalent: "")
      item.target = self
      item.tag = command.rawValue
      item.representedObject = folder
    }

    menu.addItem(.separator())
    let reveal = menu.addItem(withTitle: String(localized: .changesReveal), action: #selector(revealProject(_:)), keyEquivalent: "")
    reveal.target = self
    reveal.representedObject = folder
  }

  @objc private func runProjectCommand(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL, let command = ProjectRowCommand(rawValue: sender.tag) else { return }

    onProjectCommand(command, folder)
  }

  @objc private func revealProject(_ sender: NSMenuItem) {
    guard let folder = sender.representedObject as? URL else { return }

    NSWorkspace.shared.activateFileViewerSelecting([folder])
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
    nested[ObjectIdentifier(item as AnyObject)]?.isEmpty == false
  }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  /// Only sessions select; a click on a project row or header keeps the selection as it was.
  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    let sessions = IndexSet(indexes.filter { outlineView.item(atRow: $0) is Session })
    return sessions.isEmpty && !indexes.isEmpty ? outlineView.selectedRowIndexes : sessions
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    if item is SidebarProjectRow { return sidebarMetrics(rowSize).rowHeight }

    guard let session = item as? Session else { return 26 }

    return SidebarCell.height(style, rowSize, session)
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let project = item as? SidebarProjectRow {
      let cell = outlineView.makeView(withIdentifier: ProjectCell.identifier, owner: nil) as? ProjectCell ?? ProjectCell()
      showProject(project, in: cell)
      return cell
    }

    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    guard let session = item as? Session else { return nil }

    let cell = outlineView.makeView(withIdentifier: SidebarCell.identifier, owner: nil) as? SidebarCell ?? SidebarCell()
    cell.show(session, style: style, size: rowSize)
    return cell
  }

  func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { item is Session ? SidebarRowView(separators: style.responseLines > 0, isMenu: isMenu) : nil }

  // MARK: Reordering projects

  func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
    guard let project = item as? SidebarProjectRow else { return nil }

    let written = NSPasteboardItem()
    written.setString(project.path, forType: Self.projectRowType)
    return written
  }

  /// Project rows drop only between project rows: before a project row when over its upper half, else after it, and after a project
  /// when over its contents.
  func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
    guard info.draggingSource as? NSOutlineView === outline, info.draggingPasteboard.string(forType: Self.projectRowType) != nil else { return [] }

    guard var top = item as AnyObject? else {
      if index == NSOutlineViewDropOnItemIndex { outlineView.setDropItem(nil, dropChildIndex: rows.count) }

      return .move
    }

    while let parent = outlineView.parent(forItem: top) as AnyObject? { top = parent }

    guard let position = rows.firstIndex(where: { $0 === top }) else { return [] }

    let row = outlineView.row(forItem: top)
    let isUpperHalf = item as AnyObject? === top && outlineView.convert(info.draggingLocation, from: nil).y < outlineView.rect(ofRow: row).midY
    outlineView.setDropItem(nil, dropChildIndex: isUpperHalf ? position : position + 1)
    return .move
  }

  func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
    guard item == nil, let path = info.draggingPasteboard.string(forType: Self.projectRowType) else { return false }

    let before = rows.indices.contains(index) ? rows[index] as? SidebarProjectRow : nil
    let after = index > 0 && rows.indices.contains(index - 1) ? rows[index - 1] as? SidebarProjectRow : nil

    guard before?.path != path, after?.path != path else { return false }

    // Reloading inside the drop leaves the dragged row's old place hidden, so the move waits for the drag to end.
    let moved = URL(filePath: path, directoryHint: .isDirectory)
    let target = before.map { URL(filePath: $0.path, directoryHint: .isDirectory) }
    Task { @MainActor in onMoveProject(moved, target) }
    return true
  }

  func outlineViewItemDidExpand(_ notification: Notification) { noteDisclosure(notification, closed: false) }

  func outlineViewItemDidCollapse(_ notification: Notification) { noteDisclosure(notification, closed: true) }

  private func noteDisclosure(_ notification: Notification, closed: Bool) {
    let item = notification.userInfo?["NSObject"]

    if let project = item as? SidebarProjectRow {
      let row = outline.row(forItem: project)

      if row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? ProjectCell { showProject(project, in: cell) }
    }

    guard !isReloading else { return }

    if let session = item as? Session { toggle(&collapsed, session.id, closed) }

    if let header = item as? SidebarHeader { toggle(&collapsedSections, header.key, closed) }

    if let project = item as? SidebarProjectRow {
      toggle(&collapsedProjects, project.path, closed)
      onCollapseProjects()
    }
  }

  private func toggle(_ set: inout Set<String>, _ key: String, _ isIn: Bool) {
    if isIn { set.insert(key) } else { set.remove(key) }
  }
}

/// A row with Mail's separator when the style shows the last response: a hairline under the row from the title's leading edge, left out beside a selected row.
/// A menu's row is highlighted as `MenuRowView` is.
private final class SidebarRowView: NSTableRowView {
  private let separators: Bool
  private let isMenu: Bool

  override var isSelected: Bool {
    didSet { needsDisplay = true }
  }
  override var isNextRowSelected: Bool {
    didSet { needsDisplay = true }
  }

  override var isEmphasized: Bool {
    get { isMenu || super.isEmphasized }
    set { super.isEmphasized = newValue }
  }

  init(separators: Bool, isMenu: Bool) {
    self.separators = separators
    self.isMenu = isMenu
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarRowView is built in code") }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard separators, !isSelected, !isNextRowSelected, let cell = subviews.lazy.compactMap({ $0 as? SidebarCell }).first else { return }

    let leading = cell.convert(cell.title.frame.origin, to: self).x
    let thickness = 1 / (window?.backingScaleFactor ?? 2)
    NSColor.separatorColor.setFill()
    NSRect(x: leading, y: bounds.maxY - thickness, width: bounds.maxX - leading, height: thickness).fill()
  }
}

/// The sidebar's outline handles Return and places the disclosure triangle on the row's title line.
private final class SidebarOutlineView: NSOutlineView {
  var onReturn: () -> Void = {}
  var onResign: () -> Void = {}
  /// Where a session row's title line starts below the row's top, and its height.
  var titleLine: (top: Double, height: Double) = (0, 0)

  var isFocused: Bool { window?.firstResponder === self }

  override func selectAll(_ sender: Any?) {
    let sessions = IndexSet((0..<numberOfRows).filter { item(atRow: $0) is Session })
    selectRowIndexes(sessions, byExtendingSelection: false)
  }

  /// Only project rows drag; a drag that starts on any other row would hide its cell and move nothing.
  override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
    rowIndexes.allSatisfy { item(atRow: $0) is SidebarProjectRow } && super.canDragRows(with: rowIndexes, at: mouseDownPoint)
  }

  override func keyDown(with event: NSEvent) {
    guard event.keyCode == 36 || event.keyCode == 76 else { return super.keyDown(with: event) }

    onReturn()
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

/// A section header of a sidebar or list popover; the source list styles its label.
final class SidebarHeaderCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SidebarHeaderCell")

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    let label = cellLabel()
    textField = label
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      label.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarHeaderCell is built in code") }
}

/// The dot before a session's or project's name in a list, tinted by its status.
@MainActor let statusDotImage: NSImage = {
  let image = NSImage(size: NSSize(width: 6, height: 6), flipped: false) { rect in
    NSColor.black.setFill()
    NSBezierPath(ovalIn: rect).fill()
    return true
  }
  image.isTemplate = true
  return image
}()

/// A session's row. The style picks its parts: the title after its status dot, with a worktree symbol beside it, then the
/// last prompt in italics and the last response or what the session is doing. Every row of a style has the same height.
private final class SidebarCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
  /// Closing text as a row shows it, by the text it came from, so a refresh parses only what changed.
  private static let previews = {
    let cache = NSCache<NSString, NSString>()
    cache.countLimit = 500
    return cache
  }()
  let title = sidebarLabel()
  /// The status dot, a tinted view over the title's indented first line: a label draws a text attachment in its text color.
  private let dot = NSImageView()
  /// The title's first-line indent, the dot's room.
  private var titleIndent = 0.0
  private let worktree = NSImageView()
  private let prompt = sidebarLabel(.secondaryLabelColor)
  private let preview = sidebarLabel(.secondaryLabelColor)
  private var style = SidebarStyle()
  private var size = NSTableView.RowSizeStyle.default
  private var session: Session?
  /// While true the title is plain editable text across the row, and refreshes leave it alone.
  var isRenaming = false {
    didSet {
      guard isRenaming != oldValue else { return }

      title.isEditable = isRenaming
      title.cell?.isScrollable = isRenaming
      title.lineBreakMode = isRenaming ? .byClipping : .byTruncatingTail
      showTitle()
    }
  }

  /// Update the title when the row's selection changes.
  override var backgroundStyle: NSView.BackgroundStyle {
    didSet { showTitle() }
  }

  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    worktree.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: String(localized: .sidebarWorktree))
    worktree.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
    worktree.contentTintColor = .tertiaryLabelColor
    title.maximumNumberOfLines = 1
    title.lineBreakMode = .byTruncatingTail
    prompt.maximumNumberOfLines = 1
    prompt.lineBreakMode = .byTruncatingTail
    dot.wantsLayer = true

    for view in [title, dot, worktree, prompt, preview] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarCell is built in code") }

  private static var lineHeights: [Double: Double] = [:]

  /// A label's own line height, which runs a point above the layout manager's default at some sizes, so a second line would not fit.
  static func lineHeight(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double {
    let points = style.textPoints(size)

    if let height = lineHeights[points] { return height }

    let label = NSTextField(labelWithString: "Xg")
    label.font = .systemFont(ofSize: points)
    lineHeights[points] = label.cell!.cellSize.height
    return lineHeights[points]!
  }

  /// The lines of text each part takes: title, prompt, response; zero for a part the style hides or the session has no text for.
  private static func lineCounts(_ style: SidebarStyle, _ session: Session) -> [Int] {
    [1, style.showsPrompt && !promptText(session).isEmpty ? 1 : 0, previewText(session).isEmpty ? 0 : style.responseLines]
  }

  /// What the session is doing, else its closing text on one line without Markdown.
  private static func previewText(_ session: Session) -> String {
    if !session.activityText.isEmpty { return session.activityText }

    guard let closing = session.closing else { return "" }

    let source = String(closing.prefix(600)) as NSString

    if let cached = previews.object(forKey: source) { return cached as String }

    // Block Markdown the inline parser leaves as typed: fences, table rules and pipes, headings, quotes and list markers.
    let lines = (source as String).split(whereSeparator: \.isNewline).compactMap { line -> String? in
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      guard !trimmed.hasPrefix("```"), !trimmed.hasPrefix("~~~"), trimmed.wholeMatch(of: /\|?[\s:|-]*-[\s:|-]*\|?/) == nil else { return nil }

      let cells = trimmed.hasPrefix("|") ? trimmed.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "  ") : trimmed
      return cells.replacing(/^(?:#+|>+|[-*+]|\d+[.)])\s+/, with: "").replacing(/^\[[ xX]\]\s+/, with: "")
    }
    // Inline HTML such as `<kbd>` renders in the transcript, so a preview shows only its text.
    let joined = lines.joined(separator: " ").replacing(/<\/?(?:kbd|sub|sup|mark|ins|del|u|s|b|i|em|strong|small|br)\s*\/?>/, with: "")
    let text = (try? AttributedString(markdown: joined, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? joined
    previews.setObject(text as NSString, forKey: source)
    return text
  }

  /// The last prompt on one line, empty for an untitled session, whose title is its prompt already.
  private static func promptText(_ session: Session) -> String {
    guard session.appTitle != nil || session.customTitle != nil else { return "" }

    return (session.lastPrompt ?? session.firstPrompt)?.promptLines.joined(separator: " ") ?? ""
  }

  /// A row's height: its lines of text with 9 points above and below.
  static func height(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle, _ session: Session) -> Double {
    if style.titleOnly { return sidebarMetrics(size).rowHeight }

    let counts = lineCounts(style, session).filter { $0 > 0 }
    return 18 + Double(counts.reduce(0, +)) * lineHeight(style, size) + 2 * Double(counts.count - 1)
  }

  /// Where the first line starts below the row's top, centering the text in the row.
  static func top(_ style: SidebarStyle, _ size: NSTableView.RowSizeStyle) -> Double { style.titleOnly ? (sidebarMetrics(size).rowHeight - lineHeight(style, size)) / 2 : 9 }

  override func layout() {
    super.layout()

    guard let session else { return }

    let lineHeight = Self.lineHeight(style, size)
    let counts = Self.lineCounts(style, session)
    let leading = 2.0
    let trailing = bounds.width - 4
    var top = Self.top(style, size)
    let titleRight = trailing - (worktree.isHidden ? 0 : 15)
    // A label's fitting width leaves out the first line's indent, which makes room for the dot.
    let titleWidth = isRenaming ? titleRight - leading : min(ceil(title.fittingSize.width + titleIndent), titleRight - leading)

    title.frame = NSRect(x: leading, y: top, width: max(0, titleWidth), height: lineHeight)
    let font = title.font ?? .systemFont(ofSize: style.textPoints(size))
    let baseline = top + (lineHeight - font.ascender + font.descender) / 2 + font.ascender
    let dotSize = dot.image?.size ?? .zero
    dot.frame = NSRect(x: leading, y: round(baseline - font.capHeight / 2 - dotSize.height / 2), width: dotSize.width, height: dotSize.height)
    worktree.frame = NSRect(x: title.frame.maxX + 3, y: top + (lineHeight - 12) / 2, width: 12, height: 12)
    top += title.frame.height + 2

    for (label, count) in zip([prompt, preview], counts.dropFirst()) {
      label.isHidden = count == 0

      guard count > 0 else { continue }

      label.frame = NSRect(x: leading, y: top, width: max(0, trailing - leading), height: Double(count) * lineHeight)
      top += label.frame.height + 2
    }
  }

  func show(_ session: Session, style: SidebarStyle, size: NSTableView.RowSizeStyle) {
    self.style = style
    self.size = size
    self.session = session
    let font = NSFont.systemFont(ofSize: style.textPoints(size))
    let text = Self.previewText(session)
    let lastPrompt = Self.promptText(session)

    preview.font = font

    worktree.isHidden = session.worktree == nil
    worktree.toolTip = session.worktree.map { String(localized: .sidebarWorktreeNamed(name: $0)) }

    prompt.font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    prompt.stringValue = lastPrompt
    preview.maximumNumberOfLines = style.responseLines
    preview.lineBreakMode = style.responseLines == 1 ? .byTruncatingTail : .byWordWrapping
    preview.stringValue = text
    toolTip = [lastPrompt.isEmpty ? "" : "> " + tooltipText(lastPrompt), updatedText(session.lastActive, now: .now), tooltipText(text)].filter { !$0.isEmpty }.joined(separator: "\n\n")
    showTitle()
    needsLayout = true
  }

  /// The title after its status dot.
  private func showTitle() {
    guard let session else { return }

    if isRenaming {
      dot.isHidden = true
      title.attributedStringValue = NSAttributedString(string: session.rowTitle, attributes: [.font: title.font ?? .systemFont(ofSize: style.textPoints(size)), .foregroundColor: NSColor.labelColor])
      needsLayout = true
      return
    }

    let selected = backgroundStyle == .emphasized
    let points = style.textPoints(size)
    let font = NSFont.systemFont(ofSize: points)
    let titleFont = style.responseLines > 0 ? NSFont.boldSystemFont(ofSize: points) : font
    let titleColor = selected ? NSColor.alternateSelectedControlTextColor : session.isArchived ? .secondaryLabelColor : .labelColor
    let status = SidebarStatus(session)
    let isFailedAgent = status == .idle && session.agent != nil && session.rowStatus == .failed
    let color: NSColor?

    switch status {
    case .waiting: color = .systemOrange
    case .working: color = .systemGray
    case .idle where isFailedAgent: color = .systemRed
    case .unread, .idle: color = session.isUnread ? .systemBlue : nil
    }

    dot.isHidden = color == nil
    dot.image = color == nil ? nil : statusDotImage
    dot.contentTintColor = color
    dot.setAccessibilityLabel(isFailedAgent ? String(localized: .statusFailed) : status.title)
    if let layer = dot.layer {
      if status == .working && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        if layer.animation(forKey: "pulse") == nil {
          let pulse = CABasicAnimation(keyPath: "opacity")
          pulse.fromValue = 1.0
          pulse.toValue = 0.4
          pulse.duration = 0.75
          pulse.autoreverses = true
          pulse.repeatCount = .infinity
          pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
          layer.add(pulse, forKey: "pulse")
        }
      } else {
        layer.removeAnimation(forKey: "pulse")
      }
    }

    let titleParagraph = NSMutableParagraphStyle()
    titleParagraph.lineBreakMode = .byTruncatingTail
    titleIndent = dot.image.map { $0.size.width + ceil((" " as NSString).size(withAttributes: [.font: titleFont]).width) } ?? 0
    titleParagraph.firstLineHeadIndent = titleIndent
    title.font = titleFont
    title.attributedStringValue = NSAttributedString(string: session.rowTitle, attributes: [.font: titleFont, .foregroundColor: titleColor, .paragraphStyle: titleParagraph])
    // A dot that comes or goes changes the title's width.
    needsLayout = true
  }
}

/// A frame-laid label for a sidebar row; the row sets its lines and wrapping.
@MainActor
private func sidebarLabel(_ color: NSColor = .labelColor) -> NSTextField {
  let label = NSTextField(labelWithString: "")
  label.textColor = color
  label.cell?.truncatesLastVisibleLine = true
  return label
}
