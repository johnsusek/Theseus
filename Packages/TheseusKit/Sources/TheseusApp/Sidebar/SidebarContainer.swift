import AppKit
import TheseusCore
import TheseusUI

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
  let extensionLists: ExtensionSidebar
  /// The built-in lists; every extension list shows in `extensionLists`.
  private lazy var builtIns: [SidebarKind: SidebarList] = [.sessions: sessions, .files: files, .run: servers, .triggers: triggers, .artifacts: artifacts, .search: search, .memories: memories, .skills: skills]
  private(set) var kind: SidebarKind = .sessions
  private var savedExtensionList: SidebarKind?
  /// The extension lists in the window's scope. Setting it after the view loads starts following, since the placeholder read nothing
  /// to observe.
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

  init(sessions: SessionSidebar, files: FileSidebar, triggers: TriggerSidebar, memories: MemorySidebar, skills: SkillsSidebar, artifacts: ArtifactsSidebar, servers: ServerSidebar, extensionLists: ExtensionSidebar) {
    self.sessions = sessions
    self.extensionLists = extensionLists
    self.files = files
    self.triggers = triggers
    self.memories = memories
    self.skills = skills
    self.artifacts = artifacts
    self.servers = servers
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
    filterBar.onQuery = { [unowned self] query in list(kind).query = query }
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

    for kind in SidebarKind.builtIns {
      keepCurrent(self) { container in
        container.tints[kind] = container.list(kind).tint
        container.drawSegment(kind)
      }
    }

    keepCurrent(self) { $0.followLists() }
  }

  private func title(of kind: SidebarKind) -> String {
    guard case .extensionList(let address) = kind, let entry = entries[address] else { return kind.title }

    return entry.mount.title
  }

  private func drawSegment(_ kind: SidebarKind) {
    guard let index = segments.firstIndex(of: kind) else { return }

    var symbol = kind.symbol

    if case .extensionList(let address) = kind, let entry = entries[address], NSImage(systemSymbolName: entry.mount.systemImage, accessibilityDescription: nil) != nil { symbol = entry.mount.systemImage }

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

  private func list(_ kind: SidebarKind) -> SidebarList { builtIns[kind] ?? extensionLists }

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

    list(kind).focus()
  }

  private func showKind() {
    picker.selectedSegment = segments.firstIndex(of: kind) ?? -1
    let next = isShown ? kind : nil
    guard visibleKind != next else { return }

    defer { onVisibleKindChange(next) }

    if let previous = visibleKind {
      activation = nil
      list(previous).view.isHidden = true
    }

    guard let next else { return }

    let child = list(next)

    if child.parent == nil { place(child) }

    child.view.isHidden = false
    let activation = SidebarActivation(next)
    self.activation = activation
    let content = child.barContent
    showFilterBar(content != nil && SidebarSettings.shared.showsFilterBar)
    child.activate(activation)
    guard let content else { return }

    if let new = content.new {
      filterBar.setNew(title: new.title, action: new.action, target: new.target)
    } else {
      filterBar.hideNew()
    }

    filterBar.show(query: child.query, sortMenu: content.sortMenu, filterState: content.filterState)
  }

  /// Clears the conversations filter, which hides empty folders, so a folder just made has a row to edit.
  func clearConversationFilter() {
    guard !sessions.query.isEmpty else { return }

    sessions.query = ""
    if kind == .sessions { filterBar.field.stringValue = "" }
  }

  /// Hiding the bar also clears every query, so no hidden search narrows a list.
  private func followFilterBar() {
    let shows = SidebarSettings.shared.showsFilterBar
    showFilterBar(shows && list(kind).barContent != nil)
    guard !shows else { return }

    let filtered = builtIns.values.filter { !$0.query.isEmpty }
    guard !filtered.isEmpty else { return }

    filterBar.field.stringValue = ""

    for narrowed in filtered { narrowed.query = "" }
  }
}
