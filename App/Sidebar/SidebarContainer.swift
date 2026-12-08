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

/// Which list a project window's sidebar shows.
enum SidebarKind: Int, CaseIterable {
  case sessions, files

  var symbol: String { self == .sessions ? "bubble.left.and.bubble.right" : "folder" }
  var title: String { String(localized: self == .sessions ? .sidebarSessions : .sidebarFiles) }
}

/// A project window's left sidebar: a picker for sessions or files, as Xcode picks its navigators, over the chosen list, over the
/// filter bar. The choice is remembered, so new windows start on the list last picked. Each list keeps its own filter text.
final class SidebarContainer: NSViewController {
  private static let kindKey = "SidebarKind"
  let sessions: SessionSidebar
  let files: FileSidebar
  let commands: SessionListCommands
  private(set) var kind = SidebarKind(rawValue: UserDefaults.standard.integer(forKey: SidebarContainer.kindKey)) ?? .sessions
  private let picker = NSSegmentedControl()
  private let filterBar = SidebarFilterBar(newTitle: String(localized: .conversationNew), action: #selector(ProjectWindowController.newConversation(_:)))

  init(sessions: SessionSidebar, files: FileSidebar, commands: SessionListCommands) {
    self.sessions = sessions
    self.files = files
    self.commands = commands
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarContainer is built in code") }

  override func loadView() {
    view = NSView()
    picker.segmentCount = SidebarKind.allCases.count
    picker.trackingMode = .selectOne
    picker.controlSize = .small
    picker.selectedSegmentBezelColor = .tertiaryLabelColor
    picker.target = self
    picker.action = #selector(pick(_:))
    picker.translatesAutoresizingMaskIntoConstraints = false

    for kind in SidebarKind.allCases {
      picker.setImage(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: kind.title)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)), forSegment: kind.rawValue)
      picker.setWidth(30, forSegment: kind.rawValue)
      picker.setToolTip(kind.title, forSegment: kind.rawValue)
    }

    filterBar.translatesAutoresizingMaskIntoConstraints = false
    filterBar.onQuery = { [unowned self] query in
      if kind == .files {
        files.query = query
      } else {
        sessions.query = query
      }
    }
    view.addSubview(picker)
    view.addSubview(filterBar)

    for child in [sessions, files] as [NSViewController] {
      addChild(child)
      child.view.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(child.view)
      NSLayoutConstraint.activate([
        child.view.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 2),
        child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        child.view.bottomAnchor.constraint(equalTo: filterBar.topAnchor)
      ])
    }

    NSLayoutConstraint.activate([
      picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
      picker.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    showKind()
    keepCurrent(self) { $0.followFilterBar() }
  }

  @objc private func pick(_ sender: NSSegmentedControl) {
    guard let picked = SidebarKind(rawValue: sender.selectedSegment) else { return }

    show(picked)
  }

  /// Shows `kind`'s list and moves the keyboard to it.
  func show(_ kind: SidebarKind) {
    self.kind = kind
    UserDefaults.standard.set(kind.rawValue, forKey: Self.kindKey)
    showKind()
    view.window?.makeFirstResponder(kind == .files ? files.outline : (sessions.view as? NSScrollView)?.documentView)
  }

  private func showKind() {
    picker.selectedSegment = kind.rawValue
    sessions.view.isHidden = kind != .sessions
    files.view.isHidden = kind != .files

    if kind == .files { files.activate() }

    filterBar.show(query: kind == .files ? files.query : sessions.query, sortMenu: kind == .sessions ? SidebarMenu.order.menu(commands) : nil) { [unowned self] in
      guard kind == .files else {
        let state = filterState()
        return (.menu(state.menu), state.isOn)
      }

      return (.toggle(String(localized: .filesChangedOnly), #selector(ProjectSplitController.toggleChangedFiles(_:))), files.viewSettings.changedFilesOnly)
    }
  }

  /// Hiding the bar also clears both queries, so no hidden search narrows a list.
  private func followFilterBar() {
    let shows = SidebarSettings.shared.showsFilterBar
    filterBar.isHidden = !shows

    guard !shows, !(sessions.query.isEmpty && files.query.isEmpty) else { return }

    filterBar.field.stringValue = ""
    sessions.query = ""
    files.query = ""
  }

  /// The sessions filter menu, by message age, and whether it is on. Read inside `keepCurrent`, so a caller follows the setting.
  func filterState() -> (menu: NSMenu, isOn: Bool) { (SidebarMenu.messageAge.menu(commands), commands.style.messageAge != nil) }
}
