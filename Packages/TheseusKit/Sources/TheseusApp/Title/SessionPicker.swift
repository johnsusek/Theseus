import AppKit
import ClaudeWorkspace
import ConversationKit
import TheseusCore

/// The conversations pull-down: the window's conversations drawn as the sidebar draws them, with the pull-down's own sort, grouping
/// and filter. Picking one shows it; the + button starts a new one.
final class SessionPicker: NSViewController, PullDownList {
  let bar = SidebarFilterBar(newTitle: String(localized: .Shared.conversationNew), action: #selector(newConversation(_:)))
  let list: SessionSidebar
  private let onNew: () -> Void

  var table: NSTableView { list.table }

  init(list: SessionSidebar, onNew: @escaping () -> Void) {
    self.list = list
    self.onNew = onNew
    list.isMenu = true
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SessionPicker is built in code") }

  override func loadView() {
    addChild(list)
    view = list.view

    let commands = list.commands
    bar.setNew(title: String(localized: .Shared.conversationNew), action: #selector(newConversation(_:)), target: self)
    bar.show(query: commands.query, sortMenu: commands.sortMenu) { (commands.filterMenu, commands.filter.isOn) }
    bar.onQuery = { commands.query = $0 }
  }

  /// The first rows arrive before the popover loads the view, and the outline measures them only once it is set up as a source list.
  func show(_ layout: SidebarLayout, style: SidebarStyle, query: String) {
    loadViewIfNeeded()
    list.show(layout, style: style, query: query)
    fitPullDown()
  }

  func canPick(_ row: Int) -> Bool { (table as? NSOutlineView)?.item(atRow: row) is Session }

  func pick(_ row: Int) {
    table.selectRowIndexes([row], byExtendingSelection: false)
    list.openSelection()
  }

  @objc private func newConversation(_ sender: Any?) { onNew() }
}
