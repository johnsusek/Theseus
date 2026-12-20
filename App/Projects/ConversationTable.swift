import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A project in the Projects window's sidebar and table. One object per project, so both outlines see the same item across reloads.
@MainActor
final class ProjectRow {
  var conversations: ProjectConversations
  var path: URL { conversations.project.path }

  init(_ conversations: ProjectConversations) { self.conversations = conversations }
}

extension ConversationTally {
  /// "2 waiting, 3 working, 1 unread", or empty when nothing needs a look.
  var text: String {
    var parts: [String] = []

    if waiting > 0 { parts.append(String(localized: .projectsTallyWaiting(count: waiting))) }

    if working > 0 { parts.append(String(localized: .projectsTallyWorking(count: working))) }

    if unread > 0 { parts.append(String(localized: .projectsTallyUnread(count: unread))) }

    return parts.formatted(.list(type: .and, width: .narrow))
  }
}

/// The table's columns. The raw value is the column identifier.
enum ConversationColumn: String, CaseIterable {
  case title, status, activity, updated

  var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

  var title: String {
    switch self {
    case .title: String(localized: .projectsColumnConversation)
    case .status: String(localized: .projectsColumnStatus)
    case .activity: String(localized: .projectsColumnActivity)
    case .updated: String(localized: .projectsColumnUpdated)
    }
  }

  /// The narrowest width, which a column starts at; the table then widens Conversation and Activity to fill itself.
  var width: (minimum: Double, fills: Bool) {
    switch self {
    case .title: (160, true)
    case .status: (64, false)
    case .activity: (160, true)
    case .updated: (80, false)
    }
  }
}

/// The Projects window's table: every project's conversations under a row per project, or one project's on their own, with
/// subagents under their conversation.
final class ConversationTable: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
  private let outline = NSOutlineView()
  private let empty = NSTextField(labelWithString: String(localized: .projectsEmpty))
  /// The top-level rows: projects, or the conversations of the project the sidebar picked.
  private var rows: [AnyObject] = []
  /// The conversations under each project and the subagents under each conversation.
  private var nested: [ObjectIdentifier: [AnyObject]] = [:]
  private weak var scope: ProjectRow?
  /// Projects the user closed; every other one opens.
  private var collapsed: Set<URL> = []
  /// Conversations whose subagents the user opened, by session id.
  private var expanded: Set<String> = []
  private var isReloading = false
  /// Menus being tracked, such as a row's Answer pull-down. Changing the rows under one would drop or misroute its pick.
  private var openMenus = 0
  /// The rows a menu held back.
  private var held: (projects: [ProjectRow], children: [ObjectIdentifier: [Session]], scope: ProjectRow?)?
  /// A scroll ended, which brought other rows on screen.
  var onScroll: () -> Void = {}

  override func loadView() {
    for column in ConversationColumn.allCases {
      let tableColumn = NSTableColumn(identifier: column.identifier)
      tableColumn.title = column.title
      tableColumn.minWidth = column.width.minimum
      tableColumn.width = column.width.minimum
      tableColumn.resizingMask = column.width.fills ? [.autoresizingMask, .userResizingMask] : .userResizingMask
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
    outline.dataSource = self
    outline.delegate = self
    outline.setAccessibilityLabel(String(localized: .projectsConversations))

    let scroll = NSScrollView()
    scroll.documentView = outline
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    empty.font = .preferredFont(forTextStyle: .title3)
    empty.textColor = .secondaryLabelColor
    empty.translatesAutoresizingMaskIntoConstraints = false

    let container = NSView()
    container.addSubview(scroll)
    container.addSubview(empty)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: container.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      empty.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: container.centerYAnchor)
    ])
    view = container
    NotificationCenter.default.addObserver(self, selector: #selector(menuOpened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(menuClosed(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(scrollEnded(_:)), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
  }

  @objc private func scrollEnded(_ notification: Notification) {
    onScroll()
  }

  @objc private func menuOpened(_ notification: Notification) {
    openMenus += 1
  }

  /// Catches up on the rows a menu held back.
  @objc private func menuClosed(_ notification: Notification) {
    openMenus = max(openMenus - 1, 0)

    if openMenus == 0, let held { show(held.projects, children: held.children, scope: held.scope) }
  }

  /// Lists `scope`'s conversations, or with none every project in `projects` over its own. Rows that come and go fade while the
  /// sidebar's pick stays; another pick starts the table over from its top.
  func show(_ projects: [ProjectRow], children: [ObjectIdentifier: [Session]], scope: ProjectRow?) {
    guard openMenus == 0 else {
      held = (projects, children, scope)
      return refreshCells()
    }

    held = nil
    var nested: [ObjectIdentifier: [AnyObject]] = children.mapValues { $0 }
    var rows: [AnyObject] = projects

    if let scope {
      rows = scope.conversations.sessions
    } else {
      for project in projects { nested[ObjectIdentifier(project)] = project.conversations.sessions }
    }

    let unchanged = scope === self.scope && rows.map(ObjectIdentifier.init) == self.rows.map(ObjectIdentifier.init)
      && nested.mapValues { $0.map(ObjectIdentifier.init) } == self.nested.mapValues { $0.map(ObjectIdentifier.init) }

    guard !unchanged else { return refreshCells() }

    let selected = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as AnyObject? }
    let animates = !self.rows.isEmpty && scope === self.scope
    let oldRows = self.rows
    let oldNested = self.nested
    let newNested = nested
    self.scope = scope
    isReloading = true

    if animates {
      outline.animateChildren(of: nil, oldChildren: { $0.map { oldNested[ObjectIdentifier($0)] ?? [] } ?? oldRows }, newChildren: { $0.map { newNested[ObjectIdentifier($0)] ?? [] } ?? rows }) {
        self.rows = rows
        self.nested = newNested
      }
      refreshCells()
    } else {
      self.rows = rows
      self.nested = newNested
      outline.reloadData()

      if !rows.isEmpty { outline.scrollRowToVisible(0) }
    }

    expand(rows)
    isReloading = false
    empty.isHidden = !rows.isEmpty
    // A row that moved was removed and inserted, which drops it from the selection.
    outline.selectRowIndexes(IndexSet(selected.map { outline.row(forItem: $0) }.filter { $0 >= 0 }), byExtendingSelection: false)
  }

  /// Opens every project except the ones the user closed, and the conversations the user opened.
  private func expand(_ items: [AnyObject]) {
    for item in items {
      guard let shown = nested[ObjectIdentifier(item)] else { continue }

      if let session = item as? Session, !expanded.contains(session.id) { continue }

      if let project = item as? ProjectRow, collapsed.contains(project.path) { continue }

      outline.expandItem(item)
      expand(shown)
    }
  }

  /// Shows the current values of the rows on screen in their cells.
  func refreshCells() {
    let visible = outline.rows(in: outline.visibleRect)

    for row in visible.lowerBound..<visible.upperBound {
      guard let item = outline.item(atRow: row) else { continue }

      for (index, column) in outline.tableColumns.enumerated() {
        guard let view = outline.view(atColumn: index, row: row, makeIfNecessary: false), let kind = ConversationColumn(rawValue: column.identifier.rawValue) else { continue }

        configure(view, kind, item)
      }
    }
  }

  func session(for control: NSView) -> Session? {
    let row = outline.row(for: control)
    return row >= 0 ? outline.item(atRow: row) as? Session : nil
  }

  /// The session of the row holding `control`, with the request that row's Activity cell offers to answer.
  func request(for control: NSView) -> (session: Session, request: PermissionRequest)? {
    var cell = control.superview

    while let view = cell, !(view is ActivityCellView) { cell = view.superview }

    guard let session = session(for: control), let request = (cell as? ActivityCellView)?.listedRequest else { return nil }

    return (session, request)
  }

  /// A project shows its name and what its conversations wait on; a conversation its title, status, activity and last activity.
  private func configure(_ view: NSView, _ column: ConversationColumn, _ item: Any) {
    if let project = item as? ProjectRow {
      switch column {
      case .title: (view as? NameCellView)?.show(title: project.conversations.project.name, mark: Mark(symbol: "folder"))
      case .activity: (view as? ActivityCellView)?.show(ConversationTally(project.conversations.sessions).text, request: nil)
      case .status, .updated: (view as? NSTableCellView)?.textField?.stringValue = ""
      }
      return
    }

    guard let session = item as? Session else { return }

    switch column {
    case .title: (view as? NameCellView)?.show(title: session.rowTitle, mark: SessionMark(session)?.mark, isPinned: session.isPinned)
    case .status: (view as? NSTableCellView)?.textField?.stringValue = SidebarStatus(session).title
    case .activity: (view as? ActivityCellView)?.show(session.activityText, request: session.request, of: session)
    case .updated: (view as? NSTableCellView)?.textField?.stringValue = updatedText(session.lastActive, now: .now)
    }
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return rows.count }

    return nested[ObjectIdentifier(item as AnyObject)]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let item else { return rows[index] }

    return (nested[ObjectIdentifier(item as AnyObject)] ?? [])[index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { nested[ObjectIdentifier(item as AnyObject)] != nil }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let tableColumn, let column = ConversationColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }

    let view = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: self) ?? {
      let cell: NSView = switch column {
      case .title: NameCellView()
      case .activity: ActivityCellView()
      case .status, .updated: TextCellView()
      }

      cell.identifier = tableColumn.identifier
      return cell
    }()
    configure(view, column, item)
    return view
  }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
    guard tableColumn?.identifier == ConversationColumn.title.identifier else { return nil }

    return (item as? Session)?.rowTitle ?? (item as? ProjectRow)?.conversations.project.name
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]
    if let session = item as? Session { expanded.insert(session.id) }
    if let project = item as? ProjectRow { collapsed.remove(project.path) }
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]
    if let session = item as? Session { expanded.remove(session.id) }
    if let project = item as? ProjectRow { collapsed.insert(project.path) }
  }
}
