import AppKit
import Observation

/// A project window's own filters for its two sidebars, kept with the window's restorable state.
@MainActor @Observable
final class WindowFilters {
  /// Hours since a session's last message, nil for any time.
  var messageAge: Int?
  var fileScope = FileScope.all
}

/// A project window's left sidebar: the session list over the filter bar.
final class SidebarContainer: NSViewController {
  let sessions: SessionSidebar
  let commands: SessionListCommands
  private let filterBar = SidebarFilterBar(newTitle: String(localized: .conversationNew), action: #selector(ProjectWindowController.newConversation(_:)), height: ConversationView.promptBand)

  init(sessions: SessionSidebar, commands: SessionListCommands) {
    self.sessions = sessions
    self.commands = commands
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarContainer is built in code") }

  override func loadView() {
    addChild(sessions)
    filterBar.onQuery = { [unowned self] query in sessions.query = query }
    let stack = NSStackView(views: [sessions.view, filterBar])
    stack.orientation = .vertical
    stack.alignment = .width
    stack.spacing = 0
    view = stack
    filterBar.show(query: sessions.query, sortMenu: SidebarMenu.order.menu(commands)) { [unowned self] in filterState() }
    keepCurrent(self) { $0.followFilterBar() }
  }

  /// Hiding the bar also clears its query, so no hidden search narrows the list.
  private func followFilterBar() {
    let shows = SidebarSettings.shared.showsFilterBar
    filterBar.isHidden = !shows

    guard !shows, !sessions.query.isEmpty else { return }

    filterBar.field.stringValue = ""
    sessions.query = ""
  }

  /// The sessions filter menu, by message age, and whether it is on. Read inside `keepCurrent`, so a caller follows the setting.
  func filterState() -> (menu: NSMenu, isOn: Bool) { (SidebarMenu.messageAge.menu(commands), commands.style.messageAge != nil) }
}
