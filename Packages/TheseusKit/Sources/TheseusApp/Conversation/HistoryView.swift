import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// Return opens the selected session, or opens or closes the selected day. Esc leaves the history.
final class HistoryOutlineView: ReturnOutlineView {
  var onEscape: () -> Void = {}

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 { return onEscape() }

    super.keyDown(with: event)
  }
}

/// The history's columns. The raw value is the column identifier.
enum HistoryColumn: String, CaseIterable {
  case title, project, status, updated

  var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }
}

/// One day of the history, as an outline item. The view keeps one per day so the outline sees the same object across reloads.
final class HistoryDay {
  let day: Date
  var sessions: [Session] = []

  init(day: Date) {
    self.day = day
  }
}

/// Every session of every project, archived ones too, newest first and grouped by day, as an outline without headers.
final class HistoryView: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate {
  let outline = HistoryOutlineView()
  var onOpen: (Session) -> Void = { _ in }
  /// Shows only sessions whose title or project contains it, with every day open.
  var search = "" {
    didSet {
      // Days open and close with the search even when the same sessions match, and a search that matches nothing still empties the list.
      days = []
      reloads = true
      show(all)
    }
  }
  /// Set by a new search, so `show` reloads even when the days it finds look unchanged.
  private var reloads = false
  /// The sessions last passed to `show`, which a new search filters again.
  private var all: [Session] = []
  private var clock: Timer?
  private var days: [HistoryDay] = []
  private var dayItems: [Date: HistoryDay] = [:]
  /// Days the user closed. Every other day opens expanded.
  private var collapsed = Set<Date>()
  private var isReloading = false
  /// The days the next reload shows, set while one waits to run.
  private var pending: [(day: Date, sessions: [Session])]?

  init() {
    super.init(frame: .zero)

    // Name and Activity start equal and share every width change evenly, so they stay equal; Project and Updated keep their widths.
    for (column, width) in zip(HistoryColumn.allCases, [(200.0, 300.0), (90, 140), (200, 300), (70, 90)]) {
      let tableColumn = NSTableColumn(identifier: column.identifier)
      tableColumn.minWidth = width.0
      tableColumn.width = width.1
      tableColumn.resizingMask = column == .title || column == .status ? .autoresizingMask : []
      outline.addTableColumn(tableColumn)
    }

    outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    outline.outlineTableColumn = outline.tableColumns.first
    outline.headerView = nil
    outline.style = .plain
    outline.usesAlternatingRowBackgroundColors = true
    outline.indentationPerLevel = 0
    outline.rowHeight = 26
    outline.dataSource = self
    outline.delegate = self
    outline.target = self
    outline.doubleAction = #selector(openClicked(_:))
    outline.onReturn = { [unowned self] in open(outline.item(atRow: outline.selectedRow)) }
    outline.setAccessibilityLabel(String(localized: .historyTitle))
    documentView = outline
    drawsBackground = false
    hasVerticalScroller = true
    autohidesScrollers = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("HistoryView is built in code") }

  /// Reloads the rows when the days or their sessions changed, keeping the selection, and otherwise updates the cells on screen.
  /// Relative times and day groups move with the clock, so the list refreshes every 30 seconds while it is on screen.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateClock()
  }

  override func viewDidHide() {
    super.viewDidHide()
    updateClock()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    updateClock()
  }

  /// A hidden list lets go of its sessions; showing it again passes them to `show` anew.
  private func updateClock() {
    clock?.invalidate()
    clock = nil
    guard window != nil, !isHiddenOrHasHiddenAncestor else {
      all = []
      return
    }

    clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self.map { $0.show($0.all) } } }
  }

  func show(_ sessions: [Session]) { show(sessions, grouped: days(of: sessions)) }

  /// The sessions the list shows, by day and newest first: everything that decides its rows, but not what the cells show.
  func days(of sessions: [Session]) -> [(day: Date, sessions: [Session])] {
    let listed = sessions.filter { session in
      guard listsSession(session, archived: true) else { return false }

      return matchesHistorySearch(session, search)
    }
    return sessionsByDay(listed.sorted { $0.lastActive > $1.lastActive })
  }

  /// `grouped` is `days(of: sessions)`.
  func show(_ sessions: [Session], grouped: [(day: Date, sessions: [Session])]) {
    all = sessions
    let unchanged = grouped.map(\.day) == days.map(\.day) && zip(grouped, days).allSatisfy { new, old in new.sessions.map(ObjectIdentifier.init) == old.sessions.map(ObjectIdentifier.init) }

    if unchanged, !reloads {
      pending = nil
      return reconfigureVisible()
    }

    let waiting = pending != nil
    pending = grouped
    guard !waiting else { return }

    // The default mode doesn't run while a menu tracks, so the rows stay put under one, such as a row's Answer pull-down, whose
    // pick a reload would drop or misroute.
    RunLoop.main.perform(inModes: [.default]) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let grouped = self.pending else { return }

        self.pending = nil
        self.reload(grouped)
      }
    }
  }

  private func reload(_ grouped: [(day: Date, sessions: [Session])]) {
    reloads = false
    let selected = outline.item(atRow: outline.selectedRow) as AnyObject?
    days = grouped.map { group in
      let item = dayItems[group.day] ?? HistoryDay(day: group.day)
      item.sessions = group.sessions
      dayItems[group.day] = item
      return item
    }
    isReloading = true
    outline.reloadData()

    for day in days where search.isEmpty && collapsed.contains(day.day) { outline.collapseItem(day) }

    for day in days where !search.isEmpty || !collapsed.contains(day.day) { outline.expandItem(day) }

    isReloading = false
    let row = selected.map { outline.row(forItem: $0) } ?? -1

    if row >= 0 { outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
  }

  func session(for control: NSView) -> Session? {
    let row = outline.row(for: control)
    return row >= 0 ? outline.item(atRow: row) as? Session : nil
  }

  /// The session of the row holding `control`, with the request that row's Activity cell offers to answer.
  func request(for control: NSView) -> (session: Session, request: PermissionRequest)? {
    let row = outline.row(for: control)

    guard row >= 0, let session = outline.item(atRow: row) as? Session else { return nil }

    let cell = outline.view(atColumn: outline.column(withIdentifier: HistoryColumn.status.identifier), row: row, makeIfNecessary: false) as? ActivityCellView

    guard let request = cell?.listedRequest else { return nil }

    return (session, request)
  }

  func reconfigureVisible() {
    let visible = outline.rows(in: outline.visibleRect)

    for row in visible.lowerBound..<visible.upperBound {
      guard let item = outline.item(atRow: row) else { continue }

      for (index, column) in outline.tableColumns.enumerated() {
        guard let view = outline.view(atColumn: index, row: row, makeIfNecessary: false), let kind = HistoryColumn(rawValue: column.identifier.rawValue) else { continue }

        configure(view, kind, item)
      }
    }
  }

  /// A day shows its date and how many sessions it holds; a session's Updated column shows only its time once it is not from today.
  private func configure(_ view: NSView, _ column: HistoryColumn, _ item: Any) {
    if let day = item as? HistoryDay {
      switch column {
      case .title: (view as? NameCellView)?.show(title: dayTitle(day.day, now: .now), mark: Mark(symbol: "clock"))
      case .status: (view as? ActivityCellView)?.show(day.sessions.count == 1 ? String(localized: .historySessionsOne) : String(localized: .historySessionsMany(count: day.sessions.count)), request: nil)
      default: (view as? NSTableCellView)?.textField?.stringValue = ""
      }
      return
    }

    guard let session = item as? Session else { return }

    switch column {
    case .title:
      (view as? NameCellView)?.show(title: session.rowTitle, mark: SessionMark(session)?.mark, isDimmed: session.isArchived)
    case .project:
      (view as? NSTableCellView)?.textField?.stringValue = projectTitle(of: session)
    case .status:
      (view as? ActivityCellView)?.show(session.activityText, request: session.request, of: session)
    case .updated:
      let today = Calendar.current.isDateInToday(session.lastActive)
      (view as? NSTableCellView)?.textField?.stringValue = today ? updatedText(session.lastActive, now: .now) : session.lastActive.formatted(date: .omitted, time: .shortened)
    }
  }

  private func open(_ item: Any?) {
    if let session = item as? Session { return onOpen(session) }

    guard let day = item as? HistoryDay else { return }

    if outline.isItemExpanded(day) {
      outline.collapseItem(day)
    } else {
      outline.expandItem(day)
    }
  }

  @objc private func openClicked(_ sender: Any?) {
    open(outline.item(atRow: outline.clickedRow))
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return days.count }

    return (item as? HistoryDay)?.sessions.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let day = item as? HistoryDay else { return days[index] }

    return day.sessions[index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is HistoryDay }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let tableColumn, let column = HistoryColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }

    let view = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: self) ?? {
      let cell: NSView = switch column {
      case .title: NameCellView()
      case .status: ActivityCellView()
      case .project, .updated: TextCellView()
      }

      cell.identifier = tableColumn.identifier
      return cell
    }()
    configure(view, column, item)
    return view
  }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
    tableColumn?.identifier == HistoryColumn.title.identifier ? (item as? Session)?.rowTitle : nil
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    remember(notification, collapsed: false)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    remember(notification, collapsed: true)
  }

  /// Keeps what the user opened and closed, outside a search, which opens every day.
  private func remember(_ notification: Notification, collapsed isCollapsed: Bool) {
    guard !isReloading, search.isEmpty, let day = notification.userInfo?["NSObject"] as? HistoryDay else { return }

    if isCollapsed {
      collapsed.insert(day.day)
    } else {
      collapsed.remove(day.day)
    }
  }
}

/// Whether the History page lists a session for a search: an empty one lists every session.
@MainActor
func matchesHistorySearch(_ session: Session, _ search: String) -> Bool {
  search.isEmpty || session.rowTitle.localizedCaseInsensitiveContains(search) || projectTitle(of: session).localizedCaseInsensitiveContains(search)
}
