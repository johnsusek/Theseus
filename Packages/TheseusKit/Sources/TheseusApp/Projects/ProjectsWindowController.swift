import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusStorage
import TheseusUI

/// The Projects window: every project's conversations in one table, which the sidebar narrows to one project. Window > Projects
/// shows it. The title names what the table lists, and the subtitle counts the conversations that wait, work or are unread.
public final class ProjectsWindowController: NSWindowController, NSWindowDelegate, RowRequestActions {
  let services: AppServices
  let sidebar = ProjectsSidebar()
  let table = ConversationTable()
  private let preview: ConversationPreview
  private let previewItem: NSSplitViewItem
  private let savedFrame: SavedFrame
  /// The conversations over the preview.
  private let lower = NSSplitViewController()
  /// The conversations, or the picked section's pane in their place.
  private let body = NSViewController()
  private(set) var panes: [ProjectsSection: SectionPane] = [:]
  /// The sidebar rows picked, which Back and Forward move through.
  private(set) lazy var navigator = makeNavigator()
  /// The conversation Back or Forward selects once the place's rows list.
  var wantedSession: AnyHashable?
  private(set) var toolbar: ProjectsToolbar?
  /// The toolbar field's text as last sent, which the Search section searches for.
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

      if style.iconLists != oldValue.iconLists {
        showListView()
        toolbar?.refresh()
      }

      // A section's filters change only its own pane, which lists its rows again itself.
      guard style.filters == oldValue.filters else { return }

      if style.sidebar != oldValue.sidebar { showSidebarBar() }

      previewItem.isCollapsed = !style.showsPreview
      pane?.detailItem?.isCollapsed = !style.showsPreview
      toolbar?.refresh()
      watchRows()
    }
  }

  public init(services: AppServices) {
    self.services = services
    preview = ConversationPreview(services: services)
    previewItem = NSSplitViewItem(viewController: preview)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    savedFrame = SavedFrame(window, name: "Projects")
    super.init(window: window)

    // The table over the selected conversation's transcript.
    let listItem = NSSplitViewItem(viewController: table)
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
    body.embed(lower)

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

    if !savedFrame.restore() { window.center() }

    window.delegate = self

    for section in ProjectsSection.allCases {
      let pane = makePane(section)
      panes[section] = pane
      pane.filterBar?.restore(style.filters[section.rawValue] ?? [:])
      pane.filterBar?.onStore = { [unowned self] in style.filters[section.rawValue] = $0 }
    }

    if let search = panes[.search] as? ProjectsSearchPane {
      search.sections = { [unowned self] in ProjectsSection.allCases.compactMap { panes[$0] as? SearchableSection } }
      search.onReveal = { [unowned self] section, key in
        sidebar.pick(section)
        panes[section]?.rowTable.select(id: key)
      }
    }

    sidebar.count = { [unowned self] in panes[$0]?.count(in: $1) }
    sidebar.onPick = { [unowned self] in
      navigator.visit(sidebar.place)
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
    table.onDelete = { [unowned self] in archive(table.selectedSessions.filter { !$0.isArchived }) }
    table.onSelect = { [unowned self] in
      showPreview()
      // New Conversation's tooltip names the selected row's project.
      toolbar?.refresh()
    }
    table.onOpen = { [services] sessions in
      for session in sessions { services.windows.showConversation(session) }
    }
    sidebar.projectMenu = { [unowned self] in projectMenuItems($0) }
    showSidebarBar()
    navigator.visit(sidebar.place)
    showPick()
  }

  /// Shows the window with `section`'s row picked.
  public func show(_ section: ProjectsSection) {
    sidebar.pick(section)
    showWindow(nil)
  }

  /// Shows the sidebar's sort menu and date filter in the bar under it.
  private func showSidebarBar() {
    sidebar.bar.show(query: sidebar.query, sortMenu: projectsSortMenu(target: self)) { [unowned self] in (projectsRecencyMenu(target: self), style.sidebar.recency != .any) }
  }

  private func showPreview() {
    preview.show(table.selectedSessions, rows: table.selectedItems.count)
  }

  /// The pane of the section picked, nil while the conversations show.
  var pane: SectionPane? { sidebar.section.flatMap { panes[$0] } }

  /// The key under which the window keeps whether the list showing shows as icons.
  var listKey: String { sidebar.section?.rawValue ?? "conversations" }

  var showsIcons: Bool { style.iconLists.contains(listKey) }

  /// Shows the list showing as icons or in its table, as the window keeps for it.
  private func showListView() {
    guard let pane else { return table.showsIcons = showsIcons }

    pane.rowTable.showsIcons = showsIcons
  }

  /// Shows the picked section's pane in place of the conversations, which show for Conversations and a project. A pane's
  /// view loads the first time it shows, and the pane lists the picked project's things.
  private func showPick() {
    let shown = pane

    if let shown, shown.parent == nil { body.embed(shown) }

    lower.view.isHidden = shown != nil

    for other in panes.values where other.parent != nil { other.view.isHidden = other !== shown }

    shown?.detailItem?.isCollapsed = !style.showsPreview
    shown?.scope = sidebar.scopePath
    shown?.didShow()
    showListView()
    toolbar?.refresh()
  }

  /// Edit > Find > Find… focuses the toolbar's field, unless a text view with the keyboard finds on its own.
  override public func performTextFinderAction(_ sender: Any?) {
    guard (sender as? NSMenuItem)?.tag == NSTextFinder.Action.showFindInterface.rawValue else { return }

    toolbar?.focusSearch()
  }

  /// Return in the toolbar field searches in the Search section, and clearing the field clears its results.
  func find(_ text: String) {
    search = text
    (panes[.search] as? ProjectsSearchPane)?.find(text)
    guard !text.isEmpty, sidebar.section != .search else { return }

    sidebar.pick(.search)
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

        if self.style.grouping == .date || self.style.sidebar.grouping == .date || self.style.sidebar.recency != .any { self.watchRows() } else { self.watchCells() }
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
      let layout = projectsLayout(controller.services.workspace.projects, showsArchived: style.showsArchived, exists: listsProjectFolder)
      let scope = layout.projects.first { $0.project.path.path == controller.sidebar.scopePath }?.project.path
      let rows = projectsTable(layout, scope: scope, style: style, now: .now)
      let list = projectsList(layout.projects, style: style.sidebar, now: .now)
      // Outside this observation, so the cells it configures are not observed with the rows.
      Task { @MainActor [weak controller] in
        guard let controller, controller.rowsWatch == generation else { return }

        controller.layout = layout
        controller.show(rows, list: list, scope: scope)
        controller.watchCells()
      }
    }
  }

  /// Follows the values of the cells on screen, the counts in the subtitle and whether a conversation needs attention.
  private func watchCells() {
    cellsWatch += 1
    keepCurrent(self) { [generation = cellsWatch] controller in
      guard controller.cellsWatch == generation else { return }

      controller.table.refreshCells()
      controller.sidebar.refresh()
      controller.showTitle()
      controller.toolbar?.showAttention()
    }
  }

  private func show(_ rows: ProjectsTable, list: ProjectsList, scope: URL?) {
    sidebar.show(layout.projects, list: list)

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

    table.show(top, nested: nested, listing: "\(scope?.path ?? "")|\(style.grouping)")
    table.show(style, spansProjects: scope == nil)

    if let wanted = wantedSession {
      wantedSession = nil
      table.select(table.listedSessions.filter { AnyHashable($0.id) == wanted })
    }

    showTitle()
    toolbar?.refresh()
  }

  private func showTitle() {
    let scope = sidebar.scope

    if let section = sidebar.section, let pane {
      window?.title = scope.map { String(localized: .projectsTitleScoped(section: section.title, project: $0.project.name)) } ?? section.title
      window?.subtitle = pane.subtitle
      return
    }

    let sessions = scope?.sessions ?? layout.projects.flatMap { $0.sessions }

    window?.title = scope?.project.name ?? String(localized: .projectsConversations)
    window?.subtitle = ConversationTally(sessions).text
  }

  package func allowRow(_ sender: NSControl) {
    guard let (session, request) = table.request(for: sender) else { return }

    session.answerPermission(request, allow: true)
  }

  package func denyRow(_ sender: NSControl) {
    guard let (session, request) = table.request(for: sender) else { return }

    session.answerPermission(request, allow: false)
  }

  /// A plan or several questions read in full in their own conversation, in its project's window.
  package func reviewRow(_ sender: NSControl) {
    guard let picked = table.session(for: sender) else { return }

    services.windows.showConversation(picked)
  }
}
