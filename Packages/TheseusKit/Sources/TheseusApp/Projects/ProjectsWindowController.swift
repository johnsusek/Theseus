import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusStorage
import TheseusUI

/// The Projects window: every project's conversations in one table, which the sidebar narrows to one project. Window > Projects
/// shows it. The title names what the table lists, and the subtitle counts the conversations that wait, work or are unread.
public final class ProjectsWindowController: NSWindowController, NSWindowDelegate, RowRequestActions {
  let services: AppServices
  let sidebar = ProjectsSidebar()
  let table = ConversationTable()
  private let tiles = ConversationTiles()
  private let preview: ConversationPreview
  private let previewItem: NSSplitViewItem
  /// The conversations over the preview.
  private let lower = NSSplitViewController()
  /// The conversations, or the picked section's pane in their place.
  private let body = NSViewController()
  private(set) var panes: [ProjectsSection: ProjectsPane] = [:]
  /// The sidebar rows picked, which Back and Forward move through.
  var history = PlaceHistory<ProjectsSidebarRow.ID>()
  /// Back or Forward is moving the sidebar, which records no new place.
  var isTraveling = false
  /// The conversation Back or Forward selects once the place's rows list.
  var wantedSession: AnyHashable?
  private(set) var toolbar: ProjectsToolbar?
  /// The toolbar field's text, which a pane matches while it shows and the conversations match by title and project otherwise.
  private(set) var search = ""
  private(set) var layout = projectsLayout([]) { _ in true }
  private var groupRows: [String: GroupRow] = [:]
  private var rowsWatch = 0
  private var cellsWatch = 0
  private var clock: Timer?

  /// How the table groups, orders and filters, from the View menu and the headers.
  var style: ProjectsStyle = AppSettings.shared.read(.projectsStyle) ?? ProjectsStyle() {
    didSet {
      guard style != oldValue else { return }

      AppSettings.shared.write(style, .projectsStyle)

      // A section's filters change only its own pane, which lists its rows again itself.
      guard style.filters == oldValue.filters else { return }

      previewItem.isCollapsed = !style.showsPreview
      pane?.detailItem?.isCollapsed = !style.showsPreview

      // The selection carries over to the other view.
      if style.showsTiles != oldValue.showsTiles {
        let selected = (oldValue.showsTiles ? tiles as ConversationList : table).selectedItems
        tiles.view.isHidden = !style.showsTiles
        table.view.isHidden = style.showsTiles
        list.select(selected)
        window?.makeFirstResponder(style.showsTiles ? tiles.view : table.view)
      }

      toolbar?.refresh()
      watchRows()
    }
  }

  /// The conversations as the window shows them: in the table or as tiles.
  var list: ConversationList { style.showsTiles ? tiles : table }

  public init(services: AppServices) {
    self.services = services
    preview = ConversationPreview(services: services)
    previewItem = NSSplitViewItem(viewController: preview)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init(window: window)

    // The table or the tiles, over the selected conversation's transcript.
    let lists = NSViewController()
    lists.view = NSView()
    embed(table, in: lists)
    embed(tiles, in: lists)
    tiles.view.isHidden = !style.showsTiles
    table.view.isHidden = style.showsTiles

    let listItem = NSSplitViewItem(viewController: lists)
    lower.splitView.isVertical = false
    lower.splitView.dividerStyle = .thin
    listItem.minimumThickness = 120
    previewItem.minimumThickness = 160
    previewItem.canCollapse = true
    previewItem.isCollapsed = !style.showsPreview
    lower.addSplitViewItem(listItem)
    lower.addSplitViewItem(previewItem)
    lower.splitView.autosaveName = "ProjectsPreview"

    body.view = NSView()
    embed(lower, in: body)

    let split = NSSplitViewController()
    let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
    let content = NSSplitViewItem(viewController: body)
    sidebarItem.minimumThickness = 220
    sidebarItem.maximumThickness = 360
    content.minimumThickness = 540
    split.addSplitViewItem(sidebarItem)
    split.addSplitViewItem(content)
    split.splitView.autosaveName = "ProjectsPanels"
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.tabbingMode = .disallowed
    // Window > Projects stands for it in the menu, where its title would read as a project window's.
    window.isExcludedFromWindowsMenu = true
    // A content view controller sizes the window to its view, so the view starts at the window's size.
    split.view.frame = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
    window.contentViewController = split
    toolbar = ProjectsToolbar(window: window, host: self)
    window.center()
    window.setFrameAutosaveName("Projects")
    window.delegate = self

    for section in ProjectsSection.allCases {
      guard let pane = makePane(section) else { continue }

      panes[section] = pane
      pane.filterBar?.restore(style.filters[section.rawValue] ?? [:])
      pane.filterBar?.onStore = { [unowned self] in style.filters[section.rawValue] = $0 }
    }

    sidebar.badge = { [unowned self] section in
      guard section == .bookmarks else { return panes[section]?.badge }

      let count = bookmarkedSessions.count
      return count == 0 ? nil : count
    }
    sidebar.onPick = { [unowned self] in
      recordPlace()
      showPick()
      watchRows()

      if sidebar.section == .search { toolbar?.focusSearch() }
    }
    table.onScroll = { [unowned self] in watchCells() }
    table.onSort = { [unowned self] order, isReversed in
      style.order = order
      style.isReversed = isReversed
    }
    table.menuItems = { [unowned self] in menuItems($0, $1) }
    table.onRename = { [unowned self] in rename($0, to: $1) }
    tiles.menuItems = { [unowned self] in menuItems($0, $1) }
    table.onDelete = { [unowned self] in archive(list.selectedSessions.filter { !$0.isArchived }) }
    tiles.onDelete = table.onDelete
    table.onSelect = { [unowned self] in
      showPreview()
      // New Conversation's tooltip names the selected row's project.
      toolbar?.refresh()
    }
    tiles.onSelect = table.onSelect
    table.onOpen = { [services] sessions in
      for session in sessions { services.windows.showConversation(session) }
    }
    tiles.onOpen = table.onOpen
    sidebar.projectMenu = { [unowned self] in projectMenuItems($0) }
    history.visit(sidebar.place)
    showPick()
  }

  private func showPreview() {
    preview.show(list.selectedSessions, rows: list.selectedItems.count)
  }

  /// The pane of the section picked, nil while the conversations show.
  var pane: ProjectsPane? { sidebar.section.flatMap { panes[$0] } }

  /// Shows the picked section's pane in place of the conversations, which show for Conversations, a project and Bookmarks. A pane's
  /// view loads the first time it shows, and the pane matches the field's text.
  private func showPick() {
    let shown = pane

    if let shown, shown.parent == nil { embed(shown, in: body) }

    lower.view.isHidden = shown != nil

    for other in panes.values where other.parent != nil { other.view.isHidden = other !== shown }

    shown?.detailItem?.isCollapsed = !style.showsPreview
    shown?.find(search)
    shown?.didShow()
    toolbar?.refresh()
  }

  /// Edit > Find > Find… focuses the toolbar's field, unless a text view with the keyboard finds on its own.
  override public func performTextFinderAction(_ sender: Any?) {
    guard (sender as? NSMenuItem)?.tag == NSTextFinder.Action.showFindInterface.rawValue else { return }

    toolbar?.focusSearch()
  }

  /// The toolbar field's text changed.
  func find(_ text: String) {
    search = text
    guard let pane else { return watchRows() }

    pane.find(text)
  }

  /// Every listed conversation the Bookmarks row holds, subagents included. Reading it inside `keepCurrent` follows the bookmarks.
  private var bookmarkedSessions: [Session] {
    let ids = bookmarkedIds
    return (layout.projects.flatMap(\.sessions) + layout.children.values.joined()).filter { ids.contains($0.id) }
  }

  /// The session ids of the bookmarked conversations.
  private var bookmarkedIds: Set<String> { Set(services.linkStore.bookmarks.filter { $0.kind == .conversation }.map(\.key)) }

  private func embed(_ child: NSViewController, in parent: NSViewController) {
    parent.addChild(child)
    child.view.translatesAutoresizingMaskIntoConstraints = false
    parent.view.addSubview(child.view)
    NSLayoutConstraint.activate([
      child.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
      child.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor),
      child.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
      child.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsWindowController is built in code") }

  /// Relative times move with the clock, so the cells refresh every 30 seconds while the window is open, and date groups with them.
  override public func showWindow(_ sender: Any?) {
    super.showWindow(sender)
    watchRows()
    showPreview()
    clock?.invalidate()
    clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }

        if self.style.grouping == .date { self.watchRows() } else { self.watchCells() }
      }
    }
  }

  public func windowWillClose(_ notification: Notification) {
    rowsWatch += 1
    cellsWatch += 1
    clock?.invalidate()
    clock = nil
    preview.show([], rows: 0)
  }

  /// Keeps the rows current while the window is open. The rows follow only what decides which conversations list and in what order;
  /// the cells on screen follow their own values, so a streaming conversation refreshes its row without ordering every one again.
  private func watchRows() {
    rowsWatch += 1
    // Every project's conversations feed the rows, so streaming anywhere would rebuild them on each change without the delay.
    keepCurrent(self, coalescing: .milliseconds(250)) { [generation = rowsWatch] controller in
      guard controller.rowsWatch == generation else { return }

      let style = controller.style
      let layout = projectsLayout(controller.services.workspace.projects, showsArchived: style.showsArchived) { FileManager.default.fileExists(atPath: $0.path) }
      let scope = layout.projects.first { $0.project.path.path == controller.sidebar.scopePath }?.project.path
      let bookmarks = controller.sidebar.section == .bookmarks ? controller.bookmarkedIds : nil
      let rows = projectsTable(layout, scope: scope, style: style, search: controller.search, only: { bookmarks?.contains($0.id) ?? true }, now: .now)
      // Outside this observation, so the cells it configures are not observed with the rows.
      Task { @MainActor [weak controller] in
        guard let controller, controller.rowsWatch == generation else { return }

        controller.layout = layout
        controller.show(rows, scope: scope)
        controller.watchCells()
      }
    }
  }

  /// Follows the values of the cells on screen, the counts in the subtitle and whether a conversation needs attention.
  private func watchCells() {
    cellsWatch += 1
    keepCurrent(self) { [generation = cellsWatch] controller in
      guard controller.cellsWatch == generation else { return }

      controller.list.refreshCells()
      controller.sidebar.refreshCells()
      controller.showTitle()
      controller.toolbar?.showAttention()
    }
  }

  private func show(_ rows: ProjectsTable, scope: URL?) {
    sidebar.show(layout.projects)

    // The sidebar went back to Conversations, since the project's row is gone or hidden.
    guard sidebar.scopePath == scope?.path else { return watchRows() }

    var nested: [ObjectIdentifier: [AnyObject]] = rows.children.mapValues { $0 }
    var top: [AnyObject] = []

    switch rows.rows {
    case .flat(let sessions):
      top = sessions
    case .grouped(let groups):
      let shown = groups.map { group in
        let row = groupRows[group.id] ?? GroupRow(group)
        row.group = group
        nested[ObjectIdentifier(row)] = group.sessions
        return row
      }
      groupRows = Dictionary(shown.map { ($0.group.id, $0) }) { first, _ in first }
      top = shown
    }

    let listed = sidebar.section == .bookmarks ? ProjectsSection.bookmarks.rawValue : scope?.path ?? ""
    table.show(top, nested: nested, listing: "\(listed)|\(style.grouping)")
    table.show(style, spansProjects: scope == nil)
    tiles.show(top, nested: nested, showsProject: scope == nil && style.grouping != .project)

    if let wanted = wantedSession {
      wantedSession = nil
      list.select(list.listedSessions.filter { AnyHashable($0.id) == wanted })
    }

    showTitle()
    toolbar?.refresh()
  }

  private func showTitle() {
    if let section = sidebar.section, let pane {
      window?.title = section.title
      window?.subtitle = pane.subtitle
      return
    }

    let scope = sidebar.scope
    let sessions = sidebar.section == .bookmarks ? bookmarkedSessions : scope?.sessions ?? layout.projects.flatMap { $0.sessions }

    window?.title = sidebar.section?.title ?? scope?.project.name ?? String(localized: .projectsConversations)
    window?.subtitle = ConversationTally(sessions).text
  }

  func allowRow(_ sender: NSControl) {
    guard let (session, request) = list.request(for: sender) else { return }

    session.answerPermission(request, allow: true)
  }

  func denyRow(_ sender: NSControl) {
    guard let (session, request) = list.request(for: sender) else { return }

    session.answerPermission(request, allow: false)
  }

  /// A plan or several questions read in full in their own conversation, in its project's window.
  func reviewRow(_ sender: NSControl) {
    guard let picked = list.session(for: sender) else { return }

    services.windows.showConversation(picked)
  }
}
