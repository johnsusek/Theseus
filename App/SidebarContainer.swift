import AppKit

/// A project window's left sidebar: the session list over the filter bar.
final class SidebarContainer: NSViewController {
  let sessions: SessionSidebar
  private let filterBar = SidebarFilterBar(newTitle: String(localized: .conversationNew), action: #selector(ProjectWindowController.newConversation(_:)))

  init(sessions: SessionSidebar) {
    self.sessions = sessions
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarContainer is built in code") }

  override func loadView() {
    view = NSView()
    filterBar.translatesAutoresizingMaskIntoConstraints = false
    filterBar.onQuery = { [unowned self] query in sessions.query = query }
    view.addSubview(filterBar)
    addChild(sessions)
    sessions.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(sessions.view)
    NSLayoutConstraint.activate([
      sessions.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      sessions.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      sessions.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      sessions.view.bottomAnchor.constraint(equalTo: filterBar.topAnchor),
      filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    filterBar.show(query: sessions.query, sortMenu: SidebarMenu.order.menu(.sidebar)) { Self.filterState() }
  }

  /// The sessions filter menu, by message age, and whether it is on. Read inside `keepCurrent`, so a caller follows the setting.
  static func filterState() -> (menu: NSMenu, isOn: Bool) { (SidebarMenu.messageAge.menu(.sidebar), SidebarSettings.shared.style.messageAge != nil) }
}
