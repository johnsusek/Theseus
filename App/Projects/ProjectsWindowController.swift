import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// The Projects window: every project's conversations in one table, which the sidebar narrows to one project. Window > Projects
/// shows it. The title names what the table lists, and the subtitle counts the conversations that wait, work or are unread.
final class ProjectsWindowController: NSWindowController, NSWindowDelegate, RowRequestActions {
  private unowned let app: AppDelegate
  private let sidebar = ProjectsSidebar()
  private let table = ConversationTable()
  private var layout = projectsLayout([]) { _ in true }
  private var projectRows: [URL: ProjectRow] = [:]
  private var rowsWatch = 0
  private var cellsWatch = 0
  private var clock: Timer?

  init(app: AppDelegate) {
    self.app = app
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    super.init(window: window)

    let split = NSSplitViewController()
    let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
    let content = NSSplitViewItem(viewController: table)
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
    // No items yet; the toolbar gives the window its unified title and subtitle.
    window.toolbar = NSToolbar(identifier: "ProjectsWindowToolbar")
    window.center()
    window.setFrameAutosaveName("Projects")
    window.delegate = self
    sidebar.onPick = { [unowned self] in
      showTable()
      watchCells()
    }
    table.onScroll = { [unowned self] in watchCells() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsWindowController is built in code") }

  /// Relative times move with the clock, so the cells refresh every 30 seconds while the window is open.
  override func showWindow(_ sender: Any?) {
    super.showWindow(sender)
    watchRows()
    clock?.invalidate()
    clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.watchCells() } }
  }

  func windowWillClose(_ notification: Notification) {
    rowsWatch += 1
    cellsWatch += 1
    clock?.invalidate()
    clock = nil
  }

  /// Keeps the rows current while the window is open. The rows follow only what decides which conversations list and in what order;
  /// the cells on screen follow their own values, so a streaming conversation refreshes its row without ordering every one again.
  private func watchRows() {
    rowsWatch += 1
    keepCurrent(self) { [generation = rowsWatch] controller in
      guard controller.rowsWatch == generation else { return }

      let layout = projectsLayout(controller.app.workspace.projects) { FileManager.default.fileExists(atPath: $0.path) }
      // Outside this observation, so the cells it configures are not observed with the rows.
      Task { @MainActor [weak controller] in
        guard let controller, controller.rowsWatch == generation else { return }

        controller.layout = layout
        controller.showRows()
        controller.watchCells()
      }
    }
  }

  /// Follows the values of the cells on screen and the counts in the subtitle.
  private func watchCells() {
    cellsWatch += 1
    keepCurrent(self) { [generation = cellsWatch] controller in
      guard controller.cellsWatch == generation else { return }

      controller.table.refreshCells()
      controller.showTitle()
    }
  }

  private func showRows() {
    let rows = layout.projects.map { entry in
      let row = projectRows[entry.project.path] ?? ProjectRow(entry)
      row.conversations = entry
      return row
    }
    projectRows = Dictionary(rows.map { ($0.path, $0) }) { first, _ in first }
    sidebar.show(rows)
    showTable()
  }

  private func showTable() {
    table.show(layout.byAttention.compactMap { projectRows[$0.project.path] }, children: layout.children, scope: sidebar.scope)
    showTitle()
  }

  private func showTitle() {
    let scope = sidebar.scope

    window?.title = scope?.conversations.project.name ?? String(localized: .projectsConversations)
    window?.subtitle = ConversationTally(scope?.conversations.sessions ?? layout.projects.flatMap { $0.sessions }).text
  }

  func allowRow(_ sender: NSControl) {
    guard let (session, request) = table.request(for: sender) else { return }

    session.answerPermission(request, allow: true)
  }

  func denyRow(_ sender: NSControl) {
    guard let (session, request) = table.request(for: sender) else { return }

    session.answerPermission(request, allow: false)
  }

  func answerRow(_ sender: NSPopUpButton) {
    guard let answer = sender.selectedItem?.representedObject as? RowAnswer else { return }

    answer.session.answerQuestion(answer.request, answer.label)
  }

  /// A plan or several questions read in full in their own conversation, in its project's window.
  func reviewRow(_ sender: NSControl) {
    guard let picked = table.session(for: sender) else { return }

    app.showConversation(picked)
  }
}
