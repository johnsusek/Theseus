import AppKit
import ClaudeEngine
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

/// A group row in the table. One object per group id, so the outline keeps its place and whether it is open across reloads.
@MainActor
final class GroupRow {
  var group: ProjectsGroup

  init(_ group: ProjectsGroup) { self.group = group }
}

/// The Projects window's table: conversations under a row per group, or on their own, with subagents under their conversation. As
/// icons, each group is a section of its conversations, and subagents don't show. A drag copies the conversations' transcripts out.
final class ConversationTable: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
  private let outline = ReturnOutlineView()
  private let scroll = NSScrollView()
  private let grid = RowGrid(label: String(localized: .projectsConversations))
  private let empty = NSTextField(labelWithString: String(localized: .projectsEmpty))
  private let rowMenu = NSMenu()
  private let headerMenu = NSMenu()
  /// The top-level rows: groups, or conversations when nothing groups them.
  private var rows: [AnyObject] = []
  /// The conversations under each group and the subagents under each conversation.
  private var nested: [ObjectIdentifier: [AnyObject]] = [:]
  /// What the rows list, such as one project grouped by status. Another one starts the table over from its top.
  private var listing = ""
  /// Groups the user closed, by id; every other one opens.
  private var collapsed: Set<String> = []
  /// Conversations whose subagents the user opened, by session id.
  private var expanded: Set<String> = []
  private var isReloading = false
  /// Menus being tracked, such as a row's Answer pull-down. Changing the rows under one would drop or misroute its pick.
  private var openMenus = 0
  /// The conversation whose title is being edited in its row.
  private var renaming: Session?
  /// The rows a menu or a rename held back.
  private var held: (rows: [AnyObject], nested: [ObjectIdentifier: [AnyObject]], listing: String)?
  /// A scroll ended, which brought other rows on screen.
  var onScroll: () -> Void = {}
  /// A header click picked an order and whether it runs backwards.
  var onSort: (SidebarStyle.Order, Bool) -> Void = { _, _ in }
  /// The context menu's items for the conversations and groups it acts on.
  var menuItems: ([Session], [GroupRow]) -> [NSMenuItem] = { _, _ in [] }
  var onRename: (Session, String) -> Void = { _, _ in }
  /// Delete pressed with rows selected.
  var onDelete: () -> Void = {}
  /// The selection changed.
  var onSelect: () -> Void = {}
  /// A double-click or Return on conversations.
  var onOpen: ([Session]) -> Void = { _ in }

  var showsIcons = false {
    didSet {
      guard showsIcons != oldValue else { return }

      // The selection as the view that showed holds it, since `selectedItems` already reads the other one.
      let selected: [AnyObject] = oldValue ? sessions(grid.selectedIds) : outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as AnyObject? }
      loadViewIfNeeded()
      scroll.isHidden = showsIcons
      grid.scroll.isHidden = !showsIcons

      if showsIcons { showGrid() }

      select(selected)
      view.window?.makeFirstResponder(showsIcons ? grid.collection : outline)
      onSelect()
    }
  }

  /// The rows selected: conversations and groups, or the conversations selected as icons.
  var selectedItems: [AnyObject] {
    guard !showsIcons else { return sessions(grid.selectedIds) }

    return outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as AnyObject? }
  }

  var selectedSessions: [Session] { selectedItems.compactMap { $0 as? Session } }

  var listedSessions: [Session] {
    func walk(_ items: [AnyObject]) -> [AnyObject] { items.flatMap { [$0] + walk(nested[ObjectIdentifier($0)] ?? []) } }

    return walk(rows).compactMap { $0 as? Session }
  }

  override func loadView() {
    for column in ConversationColumn.allCases {
      let tableColumn = NSTableColumn(identifier: column.identifier)
      tableColumn.title = column.title
      tableColumn.minWidth = column.width.minimum
      tableColumn.width = column.width.minimum
      tableColumn.resizingMask = column.width.fills ? [.autoresizingMask, .userResizingMask] : .userResizingMask
      tableColumn.isHidden = column.startsHidden
      tableColumn.sortDescriptorPrototype = column.order.map { NSSortDescriptor(key: column.rawValue, ascending: $0.isAscending) }
      outline.addTableColumn(tableColumn)
    }

    outline.outlineTableColumn = outline.tableColumns.first
    outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    outline.autosaveName = "ProjectsConversations"
    outline.autosaveTableColumns = true
    outline.style = .inset
    outline.usesAlternatingRowBackgroundColors = true
    outline.rowHeight = 26
    outline.allowsMultipleSelection = true
    outline.dragsFromContent = true
    outline.setDraggingSourceOperationMask(.copy, forLocal: false)
    outline.setDraggingSourceOperationMask(.copy, forLocal: true)
    outline.dataSource = self
    outline.delegate = self
    outline.setAccessibilityLabel(String(localized: .projectsConversations))
    rowMenu.delegate = self
    headerMenu.delegate = self
    outline.menu = rowMenu
    outline.headerView?.menu = headerMenu
    outline.target = self
    outline.doubleAction = #selector(openClicked(_:))

    scroll.documentView = outline
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    grid.scroll.translatesAutoresizingMaskIntoConstraints = false
    grid.scroll.isHidden = true
    grid.onSelect = { [unowned self] in onSelect() }
    grid.onOpen = { [unowned self] in onOpen(sessions($0)) }
    grid.menuItems = { [unowned self] in menuItems(sessions($0), []) }
    grid.collection.onDelete = { [unowned self] in if !grid.selectedIds.isEmpty { onDelete() } }
    empty.font = .preferredFont(forTextStyle: .title3)
    empty.textColor = .secondaryLabelColor
    empty.translatesAutoresizingMaskIntoConstraints = false

    let container = NSView()
    container.addSubview(scroll)
    container.addSubview(grid.scroll)
    container.addSubview(empty)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: container.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      grid.scroll.topAnchor.constraint(equalTo: container.topAnchor),
      grid.scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      grid.scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      grid.scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      empty.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: container.centerYAnchor)
    ])
    view = container
    NotificationCenter.default.addObserver(self, selector: #selector(menuOpened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(menuClosed(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(scrollEnded(_:)), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
  }

  /// The listed conversations with `ids`, in that order.
  private func sessions(_ ids: [AnyHashable]) -> [Session] {
    let listed = Dictionary(listedSessions.map { (AnyHashable($0.id), $0) }) { first, _ in first }
    return ids.compactMap { listed[$0] }
  }

  /// Shows the conversations as icons: a titled section per group, or one section when nothing groups them.
  private func showGrid() {
    let item = { (session: Session) in GridItem(id: AnyHashable(session.id), name: session.rowTitle, icon: GridItem.documentIcon, file: session.transcriptFile) }
    let groups = rows.compactMap { $0 as? GroupRow }

    guard !groups.isEmpty else { return grid.show([(nil, rows.compactMap { ($0 as? Session).map(item) })]) }

    grid.show(groups.map { group in (group.group.title, (nested[ObjectIdentifier(group)] ?? []).compactMap { ($0 as? Session).map(item) }) })
  }

  @objc private func scrollEnded(_ notification: Notification) {
    onScroll()
  }

  @objc private func menuOpened(_ notification: Notification) {
    openMenus += 1
  }

  @objc private func menuClosed(_ notification: Notification) {
    openMenus = max(openMenus - 1, 0)
    showHeld()
  }

  /// Catches up on the rows a menu or a rename held back.
  private func showHeld() {
    guard openMenus == 0, renaming == nil, let held else { return }

    show(held.rows, nested: held.nested, listing: held.listing)
  }

  /// Lists `rows` with `nested` under them. Rows that come and go fade while `listing` stays; another one starts the table over
  /// from its top.
  func show(_ rows: [AnyObject], nested: [ObjectIdentifier: [AnyObject]], listing: String) {
    guard openMenus == 0, renaming == nil else {
      held = (rows, nested, listing)
      return refreshCells()
    }

    held = nil
    let unchanged = listing == self.listing && rows.map(ObjectIdentifier.init) == self.rows.map(ObjectIdentifier.init)
      && nested.mapValues { $0.map(ObjectIdentifier.init) } == self.nested.mapValues { $0.map(ObjectIdentifier.init) }

    guard !unchanged else { return refreshCells() }

    let selected = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as AnyObject? }
    let animates = !self.rows.isEmpty && listing == self.listing
    let oldRows = self.rows
    let oldNested = self.nested
    self.listing = listing
    isReloading = true

    if animates {
      outline.animateChildren(of: nil, oldChildren: { $0.map { oldNested[ObjectIdentifier($0)] ?? [] } ?? oldRows }, newChildren: { $0.map { nested[ObjectIdentifier($0)] ?? [] } ?? rows }) {
        self.rows = rows
        self.nested = nested
      }
      refreshCells()
    } else {
      self.rows = rows
      self.nested = nested
      outline.reloadData()

      if !rows.isEmpty { outline.scrollRowToVisible(0) }
    }

    expand(rows)
    isReloading = false
    empty.isHidden = !rows.isEmpty

    // The icon view keeps what still lists selected without reporting it, so a conversation that went reports here.
    if showsIcons {
      let before = grid.selectedIds
      showGrid()

      if grid.selectedIds != before { onSelect() }
    }

    // A row that moved was removed and inserted, which drops it from the selection.
    outline.selectRowIndexes(IndexSet(selected.map { outline.row(forItem: $0) }.filter { $0 >= 0 }), byExtendingSelection: false)
  }

  /// Puts the order's arrow on its column's header, and shows Project while the table lists several projects without grouping by project.
  func show(_ style: ProjectsStyle, spansProjects: Bool) {
    let column = ConversationColumn.allCases.first { $0.order == style.order }
    let descriptors = column.map { [NSSortDescriptor(key: $0.rawValue, ascending: style.order.isAscending != style.isReversed)] } ?? []
    isReloading = true
    if outline.sortDescriptors != descriptors { outline.sortDescriptors = descriptors }
    isReloading = false
    outline.tableColumn(withIdentifier: ConversationColumn.project.identifier)?.isHidden = !spansProjects || style.grouping == .project
  }

  /// Opens every group except the ones the user closed, and the conversations the user opened.
  private func expand(_ items: [AnyObject]) {
    for item in items {
      guard let shown = nested[ObjectIdentifier(item)] else { continue }

      if let session = item as? Session, !expanded.contains(session.id) { continue }

      if let group = item as? GroupRow, collapsed.contains(group.group.id) { continue }

      outline.expandItem(item)
      expand(shown)
    }
  }

  /// Shows the current values of the rows on screen in their cells.
  func refreshCells() {
    guard renaming == nil else { return }

    if showsIcons { showGrid() }

    let visible = outline.rows(in: outline.visibleRect)

    for row in visible.lowerBound..<visible.upperBound {
      guard let item = outline.item(atRow: row) else { continue }

      for (index, column) in outline.tableColumns.enumerated() where !column.isHidden {
        guard let view = outline.view(atColumn: index, row: row, makeIfNecessary: false), let kind = ConversationColumn(rawValue: column.identifier.rawValue) else { continue }

        configure(view, kind, item)
      }
    }
  }

  private func configure(_ view: NSView, _ column: ConversationColumn, _ item: Any) {
    if let group = item as? GroupRow { return column.configure(view, group: group.group) }

    if let session = item as? Session { column.configure(view, session: session) }
  }

  /// The conversation whose row holds `control`.
  func session(for control: NSView) -> Session? {
    let row = outline.row(for: control)
    return row >= 0 ? outline.item(atRow: row) as? Session : nil
  }

  /// The session of the row holding `control`, with the request its Activity cell offers to answer.
  func request(for control: NSView) -> (session: Session, request: PermissionRequest)? {
    var cell = control.superview

    while let view = cell, !(view is ActivityCellView) { cell = view.superview }

    guard let session = session(for: control), let request = (cell as? ActivityCellView)?.listedRequest else { return nil }

    return (session, request)
  }

  // MARK: Rename

  /// Edits the conversation's title in its row, opening the rows above it first; false when the table doesn't list it.
  func beginRename(_ session: Session) -> Bool {
    if showsIcons {
      renaming = session
      let began = grid.beginRename(AnyHashable(session.id)) { [unowned self] typed in
        renaming = nil
        let title = typed.trimmingCharacters(in: .whitespacesAndNewlines)

        if title != session.rowTitle { onRename(session, title) }

        showHeld()
      } cancel: { [unowned self] in
        renaming = nil
        showHeld()
      }

      if !began { renaming = nil }

      return began
    }

    for item in ancestors(of: session) { outline.expandItem(item) }

    let row = outline.row(forItem: session)
    let index = outline.column(withIdentifier: ConversationColumn.title.identifier)

    guard row >= 0, index >= 0, let field = (outline.view(atColumn: index, row: row, makeIfNecessary: true) as? NameCellView)?.textField else { return false }

    outline.scrollRowToVisible(row)
    field.isEditable = true
    field.delegate = self

    guard view.window?.makeFirstResponder(field) == true else {
      field.isEditable = false
      return false
    }

    renaming = session
    field.currentEditor()?.selectAll(nil)
    return true
  }

  /// The rows `item` sits under, outermost first.
  private func ancestors(of item: AnyObject) -> [AnyObject] {
    guard let parent = (rows + nested.values.joined()).first(where: { nested[ObjectIdentifier($0)]?.contains { $0 === item } == true }) else { return [] }

    return ancestors(of: parent) + [parent]
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    guard let field = notification.object as? NSTextField, let session = renaming else { return }

    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    renaming = nil
    field.isEditable = false
    field.delegate = nil

    // Return or Escape leaves the keyboard in the table; a click elsewhere keeps it where it went.
    if let window = view.window, window.firstResponder === field || (window.firstResponder as? NSText)?.delegate === field { window.makeFirstResponder(outline) }

    if title != session.rowTitle { onRename(session, title) }

    field.stringValue = session.rowTitle
    showHeld()
  }

  /// Escape puts the title back as it was before ending the edit.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard commandSelector == #selector(NSResponder.cancelOperation(_:)), let session = renaming else { return false }

    textView.string = session.rowTitle
    view.window?.makeFirstResponder(outline)
    return true
  }

  /// Selects `items` and shows the first, opening the rows above them first; false when none of them is listed.
  @discardableResult
  func select(_ items: [AnyObject]) -> Bool {
    if showsIcons {
      let ids = items.compactMap { ($0 as? Session).map { AnyHashable($0.id) } }
      grid.select(ids)
      return !grid.selectedIds.isEmpty
    }

    for item in items {
      for ancestor in ancestors(of: item) { outline.expandItem(ancestor) }
    }

    let indexes = IndexSet(items.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
    outline.selectRowIndexes(indexes, byExtendingSelection: false)

    if let first = indexes.first { outline.scrollRowToVisible(first) }

    return !indexes.isEmpty
  }

  // MARK: Keys and menus

  @objc private func openClicked(_ sender: Any?) {
    let row = outline.clickedRow
    guard row >= 0, let session = outline.item(atRow: row) as? Session else { return }

    onOpen(outline.isRowSelected(row) ? selectedSessions : [session])
  }

  override func keyDown(with event: NSEvent) {
    let key = event.specialKey

    if key == .carriageReturn || key == .enter, !selectedSessions.isEmpty { return onOpen(selectedSessions) }

    guard key == .delete || key == .deleteForward, outline.numberOfSelectedRows > 0 else { return super.keyDown(with: event) }

    onDelete()
  }

  /// The header's menu checks the columns showing; a row's menu acts on the selection when it holds the row, else on the row alone.
  func menuNeedsUpdate(_ menu: NSMenu) {
    if menu === headerMenu {
      menu.items = outline.tableColumns.compactMap { tableColumn in
        guard let column = ConversationColumn(rawValue: tableColumn.identifier.rawValue), column.isOptional else { return nil }

        let item = NSMenuItem(title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = tableColumn
        item.state = tableColumn.isHidden ? .off : .on
        return item
      }
      return
    }

    let row = outline.clickedRow

    guard row >= 0, let clicked = outline.item(atRow: row) as AnyObject? else { return menu.removeAllItems() }

    let items = outline.isRowSelected(row) ? outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as AnyObject? } : [clicked]
    menu.items = menuItems(items.compactMap { $0 as? Session }, items.compactMap { $0 as? GroupRow })
  }

  @objc private func toggleColumn(_ sender: NSMenuItem) {
    guard let column = sender.representedObject as? NSTableColumn else { return }

    column.isHidden.toggle()
    refreshCells()
  }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return rows.count }

    return nested[ObjectIdentifier(item as AnyObject)]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let item else { return rows[index] }

    return (nested[ObjectIdentifier(item as AnyObject)] ?? [])[index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { nested[ObjectIdentifier(item as AnyObject)] != nil }

  /// A conversation carries its transcript file.
  func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
    (item as? Session)?.transcriptFile.map { $0 as NSURL }
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let tableColumn, let column = ConversationColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }

    let view = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: self) ?? {
      let cell = column.makeCell()
      cell.identifier = tableColumn.identifier
      return cell
    }()
    configure(view, column, item)
    return view
  }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
    guard tableColumn?.identifier == ConversationColumn.title.identifier else { return nil }

    return (item as? Session)?.rowTitle ?? (item as? GroupRow)?.group.title
  }

  func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
    guard !isReloading, let descriptor = outlineView.sortDescriptors.first, let order = descriptor.key.flatMap(ConversationColumn.init)?.order else { return }

    onSort(order, descriptor.ascending != order.isAscending)
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    onSelect()
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]
    if let session = item as? Session { expanded.insert(session.id) }
    if let group = item as? GroupRow { collapsed.remove(group.group.id) }
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]
    if let session = item as? Session { expanded.remove(session.id) }
    if let group = item as? GroupRow { collapsed.insert(group.group.id) }
  }
}
