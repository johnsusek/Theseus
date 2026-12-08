import AppKit
import Observation

/// A project's sidebar filters and transcript level, shared by its windows and remembered across launches.
@MainActor @Observable
final class ProjectViewSettings {
  /// Hours since a session's last message, nil for any time.
  var messageAge: Int? { didSet { save() } }
  var changedFilesOnly = false { didSet { save() } }
  var transcriptLevel = TranscriptLevel.normal { didSet { save() } }
  @ObservationIgnored private let key: String
  private static var projects: [String: ProjectViewSettings] = [:]

  static func of(_ project: URL) -> ProjectViewSettings {
    if let settings = projects[project.path] { return settings }

    let settings = ProjectViewSettings(project: project)
    projects[project.path] = settings
    return settings
  }

  private init(project: URL) {
    key = "ProjectViewSettings \(project.path)"
    let stored = UserDefaults.standard.dictionary(forKey: key) ?? [:]
    messageAge = stored["messageAge"] as? Int
    changedFilesOnly = stored["changedFilesOnly"] as? Bool ?? false
    transcriptLevel = (stored["transcriptLevel"] as? Int).flatMap(TranscriptLevel.init) ?? .normal
  }

  private func save() {
    var stored: [String: Any] = ["changedFilesOnly": changedFilesOnly, "transcriptLevel": transcriptLevel.rawValue]

    if let messageAge { stored["messageAge"] = messageAge }

    UserDefaults.standard.set(stored, forKey: key)
  }
}

/// A project window's left sidebar: the session list over the filter bar.
final class SidebarContainer: NSViewController {
  let sessions: SessionSidebar
  let commands: SessionListCommands
  private let filterBar = SidebarFilterBar(newTitle: String(localized: .conversationNew), action: #selector(ProjectWindowController.newConversation(_:)))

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
    stack.translatesAutoresizingMaskIntoConstraints = false
    view = NSView()
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    filterBar.show(query: sessions.query, sortMenu: SidebarMenu.order.menu(commands)) { [unowned self] in
      let state = filterState()
      return (.menu(state.menu), state.isOn)
    }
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
