import AppKit
import Observation
import TheseusCore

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
  case sessions, files, triggers, search

  var symbol: String {
    switch self {
    case .sessions: "bubble.left.and.bubble.right"
    case .files: "folder"
    case .triggers: "bolt"
    case .search: "magnifyingglass"
    }
  }

  /// The magnifying glass has no filled form, so it stays as it is and only takes the accent color.
  var selectedSymbol: String { self == .search ? symbol : symbol + ".fill" }

  var title: String {
    switch self {
    case .sessions: String(localized: .sidebarSessions)
    case .files: String(localized: .sidebarFiles)
    case .triggers: String(localized: .sidebarTriggers)
    case .search: String(localized: .sidebarSearch)
    }
  }
}

/// A project window's left sidebar: borderless icon buttons for sessions, files, triggers or search results, as Xcode picks its navigators, over the chosen
/// list, over the filter bar. The choice is remembered, so new windows start on the list last picked. Each list keeps its own filter text; the Search list
/// has no filter bar, since the toolbar's search field is its query.
final class SidebarContainer: NSViewController {
  private static let kindKey = "SidebarKind"
  let sessions: SessionSidebar
  /// None in a Scratch window, which has no sidebar.
  var files: FileSidebar? {
    didSet { replaceFiles(oldValue) }
  }
  let triggers: TriggerSidebar
  let search = SearchSidebar()
  let commands: SessionListCommands
  private(set) var kind = SidebarKind(rawValue: UserDefaults.standard.integer(forKey: SidebarContainer.kindKey)) ?? .sessions
  private let picker = NSStackView()
  private let filterBar = SidebarFilterBar(newTitle: String(localized: .conversationNew), action: #selector(ProjectWindowController.newConversation(_:)))
  /// Where the lists go: down to the filter bar, or to the bottom edge while the bar is hidden.
  private let lists = NSLayoutGuide()
  private lazy var listsAboveBar = lists.bottomAnchor.constraint(equalTo: filterBar.topAnchor)
  private lazy var listsToEdge = lists.bottomAnchor.constraint(equalTo: view.bottomAnchor)

  init(sessions: SessionSidebar, triggers: TriggerSidebar, commands: SessionListCommands) {
    self.sessions = sessions
    self.triggers = triggers
    self.commands = commands
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarContainer is built in code") }

  override func loadView() {
    view = NSView()
    picker.spacing = 0
    picker.translatesAutoresizingMaskIntoConstraints = false

    for kind in SidebarKind.allCases {
      let button = NSButton(title: "", target: self, action: #selector(pick(_:)))
      button.isBordered = false
      button.setButtonType(.toggle)
      button.imagePosition = .imageOnly
      button.tag = kind.rawValue
      button.toolTip = kind.title
      button.setAccessibilityLabel(kind.title)
      // A fixed frame per button, so each takes clicks across the same rect whatever its symbol's size.
      button.widthAnchor.constraint(equalToConstant: 34).isActive = true
      button.heightAnchor.constraint(equalToConstant: 20).isActive = true
      picker.addArrangedSubview(button)
    }

    filterBar.translatesAutoresizingMaskIntoConstraints = false
    filterBar.onQuery = { [unowned self] query in
      switch kind {
      case .sessions: sessions.query = query
      case .files: files?.query = query
      case .triggers: triggers.query = query
      case .search: break
      }
    }
    view.addSubview(picker)
    view.addSubview(filterBar)
    view.addLayoutGuide(lists)

    for child in [sessions, files, triggers, search].compactMap(\.self) as [NSViewController] { place(child) }

    NSLayoutConstraint.activate([
      picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      picker.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      lists.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8),
      lists.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      lists.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    showKind()
    keepCurrent(self) { $0.followFilterBar() }
    keepCurrent(self) { $0.showSuggestArchiving() }
  }

  private func place(_ child: NSViewController) {
    addChild(child)
    child.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(child.view)
    NSLayoutConstraint.activate([
      child.view.topAnchor.constraint(equalTo: lists.topAnchor),
      child.view.leadingAnchor.constraint(equalTo: lists.leadingAnchor),
      child.view.trailingAnchor.constraint(equalTo: lists.trailingAnchor),
      child.view.bottomAnchor.constraint(equalTo: lists.bottomAnchor)
    ])
  }

  /// A hidden bar gives its room to the list.
  private func showFilterBar(_ shows: Bool) {
    filterBar.isHidden = !shows
    (shows ? listsToEdge : listsAboveBar).isActive = false
    (shows ? listsAboveBar : listsToEdge).isActive = true
  }

  /// The new files take over the old ones' filter text.
  private func replaceFiles(_ old: FileSidebar?) {
    guard files !== old else { return }

    old?.view.removeFromSuperview()
    old?.removeFromParent()
    guard isViewLoaded else { return }

    if let files {
      files.query = old?.query ?? ""
      place(files)
    }

    showKind()
  }

  @objc private func pick(_ sender: NSButton) {
    guard let picked = SidebarKind(rawValue: sender.tag) else { return }

    show(picked)
  }

  /// Shows `kind`'s list and moves the keyboard to it.
  func show(_ kind: SidebarKind) {
    self.kind = kind
    UserDefaults.standard.set(kind.rawValue, forKey: Self.kindKey)
    showKind()
    switch kind {
    case .sessions: view.window?.makeFirstResponder((sessions.view as? NSScrollView)?.documentView)
    case .files: view.window?.makeFirstResponder(files?.outline)
    case .triggers: view.window?.makeFirstResponder(triggers.outline)
    case .search: search.focus()
    }
  }

  private func showKind() {
    let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)

    for case let button as NSButton in picker.arrangedSubviews {
      guard let buttonKind = SidebarKind(rawValue: button.tag) else { continue }

      let selected = buttonKind == kind
      button.state = selected ? .on : .off
      button.image = NSImage(systemSymbolName: selected ? buttonKind.selectedSymbol : buttonKind.symbol, accessibilityDescription: buttonKind.title)?.withSymbolConfiguration(symbolConfig)
      button.contentTintColor = selected ? .controlAccentColor : .secondaryLabelColor
    }

    sessions.view.isHidden = kind != .sessions
    files?.view.isHidden = kind != .files
    triggers.view.isHidden = kind != .triggers
    search.view.isHidden = kind != .search
    showFilterBar(kind != .search && SidebarSettings.shared.showsFilterBar)

    switch kind {
    case .sessions:
      filterBar.setNew(title: String(localized: .conversationNew), action: #selector(ProjectWindowController.newConversation(_:)), target: nil)
      filterBar.show(query: sessions.query, sortMenu: SidebarMenu.order.menu(commands)) { [unowned self] in
        let state = filterState()
        return (.menu(state.menu), state.isOn)
      }
    case .files:
      files?.activate()
      filterBar.setNew(title: String(localized: .filesNewFile), action: #selector(FileSidebar.newFile(_:)), target: files)
      filterBar.show(query: files?.query ?? "", sortMenu: nil) { [unowned self] in
        (.toggle(String(localized: .filesChangedOnly), #selector(ProjectSplitController.toggleChangedFiles(_:))), files?.viewSettings.changedFilesOnly == true)
      }
    case .triggers:
      filterBar.setNew(title: String(localized: .triggerNew), action: #selector(ProjectWindowController.newTrigger(_:)), target: nil)
      filterBar.show(query: triggers.query, sortMenu: nil) { nil }
    case .search: break
    }

    showSuggestArchiving()
  }

  /// The sessions list's bar has Suggest Archiving while the Claude helpers are on.
  private func showSuggestArchiving() {
    guard kind == .sessions, GeneralSettings.shared.usesClaudeHelpers else { return filterBar.showAccessory(nil) }

    filterBar.showAccessory((.suggestArchiving, String(localized: .sidebarSuggestArchiving), #selector(ProjectWindowController.suggestArchiving(_:))))
  }

  /// Hiding the bar also clears every query, so no hidden search narrows a list.
  private func followFilterBar() {
    let shows = SidebarSettings.shared.showsFilterBar
    showFilterBar(shows && kind != .search)

    guard !shows, !(sessions.query.isEmpty && files?.query.isEmpty != false && triggers.query.isEmpty) else { return }

    filterBar.field.stringValue = ""
    sessions.query = ""
    files?.query = ""
    triggers.query = ""
  }

  /// The sessions filter menu, by message age, and whether it is on. Read inside `keepCurrent`, so a caller follows the setting.
  func filterState() -> (menu: NSMenu, isOn: Bool) { (SidebarMenu.messageAge.menu(commands), commands.style.messageAge != nil) }
}
