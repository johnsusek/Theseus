import AppKit
import TheseusCore

/// The projects column: one row per project the window holds, in the window's order, the one on screen selected, over a + button
/// that opens a folder. A click or an arrow key shows the picked project; a row's context menu acts on its project.
final class ProjectColumn: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  /// What a row's context menu asks the window to do, besides Reveal in Finder, which the column does itself.
  enum RowCommand: Int {
    case newConversation, moveToNewWindow, close
  }

  unowned let app: AppDelegate
  let projects: WindowProjects
  var onSelect: (WindowProject) -> Void = { _ in }
  var onCommand: (RowCommand, WindowProject) -> Void = { _, _ in }
  /// Runs after a drag puts the rows in a new order.
  var onReorder: () -> Void = {}
  private static let rowType = NSPasteboard.PasteboardType("net.johnsolo.theseus.project-row")
  private let table = NSTableView()
  private var entries: [ProjectEntry] = []
  private var details: [String]?
  private var isSelecting = false

  init(app: AppDelegate, projects: WindowProjects) {
    self.app = app
    self.projects = projects
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectColumn is built in code") }

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .sourceList
    table.rowSizeStyle = .default
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.allowsEmptySelection = false
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .projectsTitle))
    table.registerForDraggedTypes([Self.rowType])
    table.draggingDestinationFeedbackStyle = .gap
    table.menu = NSMenu()
    table.menu?.items = [
      rowItem(.conversationNew, #selector(runRowCommand(_:)), RowCommand.newConversation.rawValue),
      rowItem(.projectMoveToNewWindow, #selector(runRowCommand(_:)), RowCommand.moveToNewWindow.rawValue),
      rowItem(.menuFileCloseProject, #selector(runRowCommand(_:)), RowCommand.close.rawValue),
      .separator(),
      rowItem(.changesReveal, #selector(revealProject(_:)), 0)
    ]

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true

    let title = String(localized: .projectOpen)
    let open = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: title) ?? NSImage(), target: app, action: #selector(AppDelegate.openProject(_:)))
    open.bezelStyle = .circular
    open.controlSize = .large
    open.toolTip = title
    // As tall as the filter bar's field beside it, so the two + buttons line up.
    let field = NSSearchField()
    field.controlSize = .large
    let height = field.intrinsicContentSize.height
    view = NSView()

    for child in [scroll, open] {
      child.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(child)
    }

    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: open.topAnchor, constant: -ConversationView.promptMargin),
      open.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
      open.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -ConversationView.promptMargin),
      open.heightAnchor.constraint(equalToConstant: height),
      open.widthAnchor.constraint(equalToConstant: height)
    ])
  }

  private func rowItem(_ title: LocalizedStringResource, _ action: Selector, _ tag: Int) -> NSMenuItem {
    let item = NSMenuItem(title: String(localized: title), action: action, keyEquivalent: "")
    item.target = self
    item.tag = tag
    return item
  }

  /// The project of the row the context menu opened on.
  private var clicked: WindowProject? { projects.all.indices.contains(table.clickedRow) ? projects.all[table.clickedRow] : nil }

  @objc private func runRowCommand(_ sender: NSMenuItem) {
    guard let clicked, let command = RowCommand(rawValue: sender.tag) else { return }

    onCommand(command, clicked)
  }

  @objc private func revealProject(_ sender: Any?) {
    guard let clicked else { return }

    NSWorkspace.shared.activateFileViewerSelecting([clicked.project])
  }

  /// Rebuilds the rows when a project's status or activity changes, and selects the one on screen. Ages move with the clock, so the
  /// window calls this on its sidebar's ticker too.
  func refresh() {
    let scratch = app.workspace.scratchDirectory
    let showsDetail = !SidebarSettings.shared.style.titleOnly
    let entries = projects.all.map { held in
      let path = held.project.standardizedFileURL.path
      var entry = projectEntry(path, project: app.workspace.projects.first { $0.path.standardizedFileURL.path == path }, isOpen: true)
      entry.name = projectTitle(held.project, scratch: scratch)
      return entry
    }
    let details = showsDetail ? entries.map { entry in entry.activity.isEmpty && entry.lastActive != .distantPast ? updatedText(entry.lastActive, now: .now) : entry.activity } : nil

    // A reload moves the selection to the first row, since the column always has one, which is not the user's pick.
    isSelecting = true
    defer { isSelecting = false }

    if entries != self.entries || details != self.details {
      let heightChanged = (details == nil) != (self.details == nil)
      self.entries = entries
      self.details = details
      table.reloadData()

      if heightChanged { table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<entries.count)) }
    }

    guard let shown = projects.all.firstIndex(where: { $0 === projects.shown }), table.selectedRow != shown else { return }

    table.selectRowIndexes([shown], byExtendingSelection: false)
    table.scrollRowToVisible(shown)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { tableView.rowHeight + (details == nil ? 0 : ProjectCell.detailHeight) }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let cell = tableView.makeView(withIdentifier: ProjectCell.identifier, owner: nil) as? ProjectCell ?? ProjectCell()
    cell.show(entries[row], isCurrent: nil, detail: details?[row])
    return cell
  }

  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
    let item = NSPasteboardItem()
    item.setString(String(row), forType: Self.rowType)
    return item
  }

  func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
    guard info.draggingSource as? NSTableView === table else { return [] }

    if dropOperation == .on { tableView.setDropRow(row, dropOperation: .above) }

    return .move
  }

  func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
    guard let source = info.draggingPasteboard.string(forType: Self.rowType).flatMap(Int.init), source != row, source + 1 != row else { return false }

    projects.move(from: source, to: row)
    refresh()
    onReorder()
    return true
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isSelecting, projects.all.indices.contains(table.selectedRow) else { return }

    let picked = projects.all[table.selectedRow]

    if picked !== projects.shown { onSelect(picked) }
  }
}
