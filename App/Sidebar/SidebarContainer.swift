import AppKit
import Observation
import TheseusCore
import TheseusUI

/// A project's sidebar filters and transcript level, shared by its windows and remembered across launches.
@MainActor @Observable
final class ProjectViewSettings {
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
    changedFilesOnly = stored["changedFilesOnly"] as? Bool ?? false
    transcriptLevel = (stored["transcriptLevel"] as? Int).flatMap(TranscriptLevel.init) ?? .normal
  }

  private func save() {
    UserDefaults.standard.set(["changedFilesOnly": changedFilesOnly, "transcriptLevel": transcriptLevel.rawValue], forKey: key)
  }
}

/// Owns observations for as long as a sidebar list is shown.
@MainActor
final class SidebarActivation {
  let kind: SidebarKind

  init(_ kind: SidebarKind) { self.kind = kind }
}

/// A project window's sidebar: a segmented control picking sessions, files, triggers, memories, skills, artifacts, servers and tasks, search results or an extension's list, as
/// Xcode picks its navigators, over the chosen list, over the filter bar. The choice is remembered, so new windows start on the list last picked. Each list keeps its own filter text; the
/// Run, Search and extension lists have no filter bar: launch.json's servers and tasks.json's tasks come in handfuls, and the toolbar's search field is Search's query. The picker's
/// context menu hides any list from it, in every window.
final class SidebarContainer: NSViewController, NSMenuDelegate {
  private static let kindKey = "SidebarKind"
  let sessions: SessionSidebar
  let files: FileSidebar
  let triggers: TriggerSidebar
  let memories: MemorySidebar
  let skills: SkillsSidebar
  let artifacts: ArtifactsSidebar
  let servers: ServerSidebar
  let search = SearchSidebar()
  let extensionLists = ExtensionSidebar()
  let commands: SessionListCommands
  private(set) var kind: SidebarKind = .sessions
  private var savedExtensionList: SidebarKind?
  var refreshTriggers: () -> Void = {}
  /// Setting it after the view loads starts following, since the placeholder read nothing to observe.
  var triggerItems: () -> [TriggerItem] = { [] } {
    didSet { if isViewLoaded { keepCurrent(self) { $0.followTriggers() } } }
  }
  /// The extension lists in the window's scope. Setting it after the view loads starts following, as `triggerItems` does.
  var listEntries: () -> [ExtensionListEntry] = { [] } {
    didSet { if isViewLoaded { keepCurrent(self) { $0.followLists() } } }
  }
  /// The kinds the picker has a segment for, in its order.
  private var segments: [SidebarKind] = []
  private var entries: [MountAddress: ExtensionListEntry] = [:]
  /// Each segment's tint, which outlasts the picker being rebuilt.
  private var tints: [SidebarKind: NSColor] = [:]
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

  init(sessions: SessionSidebar, files: FileSidebar, triggers: TriggerSidebar, memories: MemorySidebar, skills: SkillsSidebar, artifacts: ArtifactsSidebar, servers: ServerSidebar, commands: SessionListCommands) {
    self.sessions = sessions
    self.files = files
    self.triggers = triggers
    self.memories = memories
    self.skills = skills
    self.artifacts = artifacts
    self.servers = servers
    self.commands = commands
    super.init(nibName: nil, bundle: nil)

    guard let saved = UserDefaults.standard.string(forKey: Self.kindKey).flatMap(SidebarKind.init(key:)) else { return }

    if case .extensionList = saved {
      savedExtensionList = saved
    } else {
      kind = saved
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarContainer is built in code") }

  override func loadView() {
    view = NSView()
    picker.trackingMode = .selectOne
    picker.font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
    picker.segmentDistribution = .fillEqually
    picker.borderShape = .capsule

    if #available(macOS 27, *) { picker.role = .tabs }

    picker.target = self
    picker.action = #selector(pick(_:))
    picker.translatesAutoresizingMaskIntoConstraints = false
    picker.menu = NSMenu()
    picker.menu?.delegate = self
    picker.menu?.autoenablesItems = false
    segments = visibleKinds()
    rebuildPicker()

    filterBar.translatesAutoresizingMaskIntoConstraints = false
    filterBar.onQuery = { [unowned self] query in
      switch kind {
      case .sessions: commands.query = query
      case .files: files.query = query
      case .triggers: triggers.query = query
      case .memories: memories.query = query
      case .skills: skills.query = query
      case .artifacts: artifacts.query = query
      case .run, .search, .extensionList: break
      }
    }
    view.addSubview(picker)
    view.addSubview(filterBar)
    view.addLayoutGuide(lists)

    NSLayoutConstraint.activate([
      picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
      picker.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
      picker.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
      lists.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8),
      lists.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      lists.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      filterBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    showKind()
    keepCurrent(self) { $0.followFilterBar() }
    keepCurrent(self) { $0.followServers() }
    keepCurrent(self) { $0.followFiles() }
    keepCurrent(self) { $0.followTriggers() }
    keepCurrent(self) { $0.followArtifacts() }
    keepCurrent(self) { $0.followLists() }
  }

  /// Tints `kind`'s segment symbol; no color keeps the plain template look.
  private func mark(_ kind: SidebarKind, color: NSColor?) {
    tints[kind] = color
    drawSegment(kind)
  }

  private func title(of kind: SidebarKind) -> String {
    guard case .extensionList(let address) = kind, let entry = entries[address] else { return kind.title }

    return entry.title
  }

  private func drawSegment(_ kind: SidebarKind) {
    guard let index = segments.firstIndex(of: kind) else { return }

    var symbol = kind.symbol

    if case .extensionList(let address) = kind, let entry = entries[address], NSImage(systemSymbolName: entry.systemImage, accessibilityDescription: nil) != nil { symbol = entry.systemImage }

    var image = NSImage(systemSymbolName: symbol, accessibilityDescription: title(of: kind))

    if let color = tints[kind] { image = image?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color])) }

    picker.setImage(image, forSegment: index)
  }

  private func rebuildPicker() {
    picker.segmentCount = segments.count

    for (index, kind) in segments.enumerated() {
      drawSegment(kind)
      picker.setToolTip(kind.tag < 0 ? title(of: kind) : withShortcut(kind.title, #selector(ProjectSplitController.showSidebarKind(_:)), tag: kind.tag), forSegment: index)
    }

    picker.selectedSegment = segments.firstIndex(of: kind) ?? -1
  }

  /// Every list the window has: the built-ins, then each extension list in scope.
  private var allKinds: [SidebarKind] { SidebarKind.builtIns + listEntries().map { .extensionList($0.address) } }

  /// The lists the user has not hidden. One always stays, so the picker is never empty.
  private func visibleKinds() -> [SidebarKind] {
    let hidden = SidebarSettings.shared.hiddenLists
    let visible = allKinds.filter { !hidden.contains($0.key) }

    return visible.isEmpty ? [.sessions] : visible
  }

  var visibleExtensionLists: [ExtensionListEntry] {
    let hidden = SidebarSettings.shared.hiddenLists
    return listEntries().filter { !hidden.contains(SidebarKind.extensionList($0.address).key) }
  }

  /// Keeps the picker to the window's lists that are not hidden, and leaves a list once it is hidden. A shown extension list whose
  /// extension has not loaded yet keeps its page and waits for its segment.
  private func followLists() {
    let listed = listEntries()
    let previous = entries

    entries = Dictionary(listed.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
    segments = visibleKinds()
    rebuildPicker()

    var kept = Set(listed.map(\.address))

    if case .extensionList(let address) = kind {
      if previous[address] != nil, entries[address] == nil, let first = segments.first {
        select(first)
      } else {
        kept.insert(address)
      }
    }

    extensionLists.keep(kept)

    if SidebarSettings.shared.hiddenLists.contains(kind.key), let first = segments.first { select(first) }
  }

  func removeArtifact(_ artifact: String) {
    extensionLists.removeArtifact(artifact)

    if case .extensionList(let address) = savedExtensionList, address.artifact == artifact {
      savedExtensionList = nil
    }

    if case .extensionList(let address) = kind, address.artifact == artifact {
      let next = visibleKinds().first { kind in
        guard case .extensionList(let address) = kind else { return true }
        return address.artifact != artifact
      }

      select(next ?? .sessions)
    }

    if isViewLoaded { followLists() }
  }

  /// The list was removed from its extension, so the sidebar goes to the first list left.
  func listGone(_ address: MountAddress) {
    extensionLists.keep(Set(entries.keys).subtracting([address]))
    guard kind == .extensionList(address), let first = segments.first(where: { $0 != kind }) else { return }

    select(first)
  }

  // MARK: Picker menu

  func menuNeedsUpdate(_ menu: NSMenu) {
    let hidden = SidebarSettings.shared.hiddenLists
    let kinds = allKinds
    let visible = kinds.filter { !hidden.contains($0.key) }

    menu.removeAllItems()

    for kind in kinds {
      if kind.tag < 0, menu.items.count == SidebarKind.builtIns.count { menu.addItem(.separator()) }

      let item = NSMenuItem(title: title(of: kind), action: #selector(toggleShown(_:)), keyEquivalent: "")
      let shown = !hidden.contains(kind.key)

      item.target = self
      item.representedObject = kind.key
      item.state = shown ? .on : .off
      item.isEnabled = !(shown && visible.count == 1)
      menu.addItem(item)
    }
  }

  /// Hides a list from the picker and the View menu in every window, or shows it again.
  @objc private func toggleShown(_ sender: NSMenuItem) {
    guard let key = sender.representedObject as? String else { return }

    if SidebarSettings.shared.hiddenLists.remove(key) == nil { SidebarSettings.shared.hiddenLists.insert(key) }
  }

  /// Run is green while the project has servers or tasks.
  private func followServers() {
    mark(.run, color: servers.servers.entries.isEmpty ? nil : .systemGreen)
  }

  /// Files is teal while git has any change in the project.
  private func followFiles() {
    mark(.files, color: files.git.paths.isEmpty ? nil : .systemTeal)
  }

  /// Triggers is yellow while the project has any.
  private func followTriggers() {
    mark(.triggers, color: triggerItems().isEmpty ? nil : .systemYellow)
  }

  /// Artifacts is brown while the project has any.
  private func followArtifacts() {
    mark(.artifacts, color: (artifacts.discovery.artifacts ?? []).isEmpty ? nil : .systemBrown)
  }

  private func list(for kind: SidebarKind) -> NSViewController {
    switch kind {
    case .sessions: sessions
    case .files: files
    case .triggers: triggers
    case .memories: memories
    case .skills: skills
    case .artifacts: artifacts
    case .run: servers
    case .search: search
    case .extensionList: extensionLists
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
    guard segments.indices.contains(sender.selectedSegment) else { return }

    show(segments[sender.selectedSegment])
  }

  func setShown(_ shown: Bool) {
    guard isShown != shown else { return }

    loadViewIfNeeded()
    isShown = shown
    showKind()
  }

  /// Shows `kind`'s list and moves the keyboard to it. A hidden list asked for by name gets its segment back.
  func show(_ kind: SidebarKind) {
    SidebarSettings.shared.hiddenLists.remove(kind.key)
    select(kind)
    focus()
  }

  /// Restores a saved app list after the loader registers the destination window's artifacts.
  func restoreExtensionList() {
    guard let saved = savedExtensionList else { return }

    savedExtensionList = nil
    let available = visibleKinds()
    kind = available.contains(saved) ? saved : (available.first ?? .sessions)

    if isViewLoaded { showKind() }
  }

  private func select(_ kind: SidebarKind) {
    savedExtensionList = nil
    self.kind = kind
    UserDefaults.standard.set(kind.key, forKey: Self.kindKey)
    guard isViewLoaded else { return }

    showKind()
  }

  func focus() {
    guard let kind = visibleKind else { return }

    switch kind {
    case .sessions: view.window?.makeFirstResponder((sessions.view as? NSScrollView)?.documentView)
    case .files: view.window?.makeFirstResponder(files.outline)
    case .triggers: view.window?.makeFirstResponder(triggers.outline)
    case .memories: view.window?.makeFirstResponder(memories.outline)
    case .skills: view.window?.makeFirstResponder(skills.outline)
    case .artifacts: view.window?.makeFirstResponder(artifacts.outline)
    case .run: view.window?.makeFirstResponder(servers.outline)
    case .search: search.focus()
    case .extensionList: view.window?.makeFirstResponder(extensionLists.shown?.view.remote)
    }
  }

  private func showKind() {
    picker.selectedSegment = segments.firstIndex(of: kind) ?? -1
    let next = isShown ? kind : nil
    guard visibleKind != next else { return }

    defer { onVisibleKindChange(next) }

    if let previous = visibleKind {
      activation = nil
      list(for: previous).view.isHidden = true

      if previous == .memories { memories.deactivate() }
      if case .extensionList = previous { extensionLists.hide() }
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
      filterBar.show(query: commands.query, sortMenu: SidebarMenu.order.menu(commands)) { nil }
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
      keepCurrent(activation) { [weak self] _ in self?.memories.refreshInstructions() }
      filterBar.hideNew()
      filterBar.show(query: memories.query, sortMenu: memories.sortMenu) { nil }
    case .skills:
      skills.reload()
      filterBar.hideNew()
      filterBar.show(query: skills.query, sortMenu: skills.sortMenu) { nil }
    case .artifacts:
      artifacts.activate(activation)
      filterBar.hideNew()
      filterBar.show(query: artifacts.query, sortMenu: nil) { nil }
    case .run: servers.activate(activation)
    case .search: search.activate(activation)
    case .extensionList(let address): extensionLists.show(address)
    }
  }

  /// Clears the conversations filter, which hides empty folders, so a folder just made has a row to edit.
  func clearConversationFilter() {
    guard !commands.query.isEmpty else { return }

    commands.query = ""
    if kind == .sessions { filterBar.field.stringValue = "" }
  }

  /// Hiding the bar also clears every query, so no hidden search narrows a list.
  private func followFilterBar() {
    let shows = SidebarSettings.shared.showsFilterBar
    showFilterBar(shows && kind.hasFilterBar)

    guard !shows, !(commands.query.isEmpty && files.query.isEmpty && triggers.query.isEmpty && memories.query.isEmpty && skills.query.isEmpty && artifacts.query.isEmpty) else { return }

    filterBar.field.stringValue = ""
    commands.query = ""
    files.query = ""
    triggers.query = ""
    memories.query = ""
    skills.query = ""
    artifacts.query = ""
  }
}
