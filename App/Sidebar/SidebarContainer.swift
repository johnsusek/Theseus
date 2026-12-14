import AppKit
import Observation
import TheseusCore
import TheseusUI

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
  case sessions, files, servers, triggers, artifacts, search, memories, info

  var symbol: String {
    switch self {
    case .sessions: "bubble.left.and.bubble.right"
    case .files: "folder"
    case .servers: "server.rack"
    case .triggers: "bolt"
    case .artifacts: "fossil.shell"
    case .search: "magnifyingglass"
    case .memories: "brain"
    case .info: "info.circle"
    }
  }

  var hasFilterBar: Bool { self != .servers && self != .search && self != .info }

  var title: String {
    switch self {
    case .sessions: String(localized: SidebarSection.sessionsTitle)
    case .files: String(localized: .sidebarFiles)
    case .triggers: String(localized: .sidebarTriggers)
    case .memories: String(localized: .sidebarMemories)
    case .artifacts: String(localized: .sidebarArtifacts)
    case .servers: String(localized: .sidebarServers)
    case .search: String(localized: .sidebarSearch)
    case .info: String(localized: .sidebarInfo)
    }
  }
}

/// Owns observations for as long as a sidebar list is shown.
@MainActor
final class SidebarActivation {
  let kind: SidebarKind

  init(_ kind: SidebarKind) { self.kind = kind }
}

/// A project window's sidebar: a segmented control picking sessions, files, triggers, memories, artifacts, servers, search results or project info, as Xcode picks its
/// navigators, over the chosen list, over the filter bar. The choice is remembered, so new windows start on the list last picked. Each list keeps its own filter text; the Servers, Search and Info lists
/// have no filter bar: launch.json's servers come in handfuls, the toolbar's search field is Search's query, and Info is read top to bottom, with type-select for its longer lists.
final class SidebarContainer: NSViewController {
  private static let kindKey = "SidebarKind"
  let sessions: SessionSidebar
  let files: FileSidebar
  let triggers: TriggerSidebar
  let memories: MemorySidebar
  let artifacts: ArtifactsSidebar
  let servers: ServerSidebar
  let search = SearchSidebar()
  let info: ProjectInfoSidebar
  let commands: SessionListCommands
  private(set) var kind = SidebarKind(rawValue: UserDefaults.standard.integer(forKey: SidebarContainer.kindKey)) ?? .sessions
  var refreshTriggers: () -> Void = {}
  var onVisibleKindChange: (SidebarKind?) -> Void = { _ in }
  private var isShown = false
  private var activation: SidebarActivation?
  var visibleKind: SidebarKind? { activation?.kind }
  private let picker = NSSegmentedControl()
  private let filterBar = SidebarFilterBar(newTitle: String(localized: .conversationNew), action: #selector(ProjectWindowController.newConversation(_:)))
  /// Where the lists go: down to the filter bar, or to the bottom edge while the bar is hidden.
  private let lists = NSLayoutGuide()
  private lazy var listsAboveBar = lists.bottomAnchor.constraint(equalTo: filterBar.topAnchor)
  private lazy var listsToEdge = lists.bottomAnchor.constraint(equalTo: view.bottomAnchor)

  init(sessions: SessionSidebar, files: FileSidebar, triggers: TriggerSidebar, memories: MemorySidebar, artifacts: ArtifactsSidebar, servers: ServerSidebar, info: ProjectInfoSidebar, commands: SessionListCommands) {
    self.sessions = sessions
    self.files = files
    self.triggers = triggers
    self.memories = memories
    self.artifacts = artifacts
    self.servers = servers
    self.info = info
    self.commands = commands
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarContainer is built in code") }

  override func loadView() {
    view = NSView()
    picker.trackingMode = .selectOne
    picker.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
    picker.segmentDistribution = .fillEqually
    picker.borderShape = .capsule

    if #available(macOS 27, *) { picker.role = .tabs }

    picker.segmentCount = SidebarKind.allCases.count
    picker.target = self
    picker.action = #selector(pick(_:))
    picker.translatesAutoresizingMaskIntoConstraints = false

    for kind in SidebarKind.allCases {
      picker.setImage(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: kind.title), forSegment: kind.rawValue)
      picker.setToolTip(withShortcut(kind.title, #selector(ProjectSplitController.showSidebarKind(_:)), tag: kind.rawValue), forSegment: kind.rawValue)
    }

    filterBar.translatesAutoresizingMaskIntoConstraints = false
    filterBar.onQuery = { [unowned self] query in
      switch kind {
      case .sessions: commands.query = query
      case .files: files.query = query
      case .triggers: triggers.query = query
      case .memories: memories.query = query
      case .artifacts: artifacts.query = query
      case .servers, .search, .info: break
      }
    }
    view.addSubview(picker)
    view.addSubview(filterBar)
    view.addLayoutGuide(lists)

    NSLayoutConstraint.activate([
      picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
      picker.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      picker.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 8),
      picker.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -8),
      lists.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8),
      lists.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      lists.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    showKind()
    keepCurrent(self) { $0.followFilterBar() }
  }

  private func list(for kind: SidebarKind) -> NSViewController {
    switch kind {
    case .sessions: sessions
    case .files: files
    case .triggers: triggers
    case .memories: memories
    case .artifacts: artifacts
    case .servers: servers
    case .search: search
    case .info: info
    }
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

  @objc private func pick(_ sender: NSSegmentedControl) {
    guard let picked = SidebarKind(rawValue: sender.selectedSegment) else { return }

    show(picked)
  }

  func setShown(_ shown: Bool) {
    guard isShown != shown else { return }

    loadViewIfNeeded()
    isShown = shown
    showKind()
  }

  /// Shows `kind`'s list and moves the keyboard to it.
  func show(_ kind: SidebarKind) {
    self.kind = kind
    UserDefaults.standard.set(kind.rawValue, forKey: Self.kindKey)
    guard isViewLoaded else { return }

    showKind()
    focus()
  }

  func focus() {
    guard let kind = visibleKind else { return }

    switch kind {
    case .sessions: view.window?.makeFirstResponder((sessions.view as? NSScrollView)?.documentView)
    case .files: view.window?.makeFirstResponder(files.outline)
    case .triggers: view.window?.makeFirstResponder(triggers.outline)
    case .memories: view.window?.makeFirstResponder(memories.outline)
    case .artifacts: view.window?.makeFirstResponder(artifacts.outline)
    case .servers: view.window?.makeFirstResponder(servers.outline)
    case .search: search.focus()
    case .info: view.window?.makeFirstResponder(info.outline)
    }
  }

  private func showKind() {
    picker.selectedSegment = kind.rawValue
    let next = isShown ? kind : nil
    guard visibleKind != next else { return }

    defer { onVisibleKindChange(next) }

    if let previous = visibleKind {
      activation = nil
      list(for: previous).view.isHidden = true

      if previous == .memories { memories.deactivate() }

      if previous == .info { info.deactivate() }
    }

    guard let next else { return }

    let child = list(for: next)

    if child.parent == nil { place(child) }

    child.view.isHidden = false
    let activation = SidebarActivation(next)
    self.activation = activation
    showFilterBar(kind.hasFilterBar && SidebarSettings.shared.showsFilterBar)

    switch kind {
    case .sessions:
      filterBar.setNew(title: String(localized: .conversationNew), action: #selector(ProjectWindowController.newConversation(_:)), target: nil)
      filterBar.show(query: commands.query, sortMenu: SidebarMenu.order.menu(commands)) { [unowned self] in filterState() }
    case .files:
      files.activate()
      filterBar.setNew(title: String(localized: .filesNewFile), action: #selector(FileSidebar.newFile(_:)), target: files)
      filterBar.show(query: files.query, sortMenu: nil) { [unowned self] in
        let menu = NSMenu(title: String(localized: .sidebarFilter))
        menu.addItem(withTitle: String(localized: .filesChangedOnly), action: #selector(ProjectSplitController.toggleChangedFiles(_:)), keyEquivalent: "")
        return (menu, files.viewSettings.changedFilesOnly)
      }
    case .triggers:
      keepCurrent(activation) { [weak self] _ in self?.refreshTriggers() }
      filterBar.setNew(title: String(localized: .triggerNew), action: #selector(ProjectWindowController.newTrigger(_:)), target: nil)
      filterBar.show(query: triggers.query, sortMenu: nil) { nil }
    case .memories:
      memories.activate()
      filterBar.hideNew()
      filterBar.show(query: memories.query, sortMenu: memories.sortMenu) { nil }
    case .artifacts:
      artifacts.activate(activation)
      filterBar.hideNew()
      filterBar.show(query: artifacts.query, sortMenu: nil) { nil }
    case .servers: servers.activate(activation)
    case .info: keepCurrent(activation) { [weak self] _ in self?.info.refresh() }
    case .search: search.activate(activation)
    }
  }

  /// Hiding the bar also clears every query, so no hidden search narrows a list.
  private func followFilterBar() {
    let shows = SidebarSettings.shared.showsFilterBar
    showFilterBar(shows && kind.hasFilterBar)

    guard !shows, !(commands.query.isEmpty && files.query.isEmpty && triggers.query.isEmpty && memories.query.isEmpty && artifacts.query.isEmpty) else { return }

    filterBar.field.stringValue = ""
    commands.query = ""
    files.query = ""
    triggers.query = ""
    memories.query = ""
    artifacts.query = ""
  }

  /// The sessions filter menu, by message age, and whether it is on. Read inside `keepCurrent`, so a caller follows the setting.
  func filterState() -> (menu: NSMenu, isOn: Bool) { (SidebarMenu.messageAge.menu(commands), commands.style.messageAge != nil) }
}
