import AppKit
import ConversationKit
import TheseusCore

/// A project window's sidebar: a segmented control picking sessions, files, library, triggers, servers and tasks or search results, as
/// Xcode picks its navigators, over the chosen list, over the filter bar. The choice and the filter bar are the window's own, saved with it. Each list keeps its own filter text; the
/// Run and Search lists have no filter bar: launch.json's servers and tasks.json's tasks come in handfuls, and the toolbar's search field is Search's query. The picker's
/// context menu hides any list from it, in every window.
final class SidebarContainer: NSViewController, NSMenuDelegate {
  private unowned let window: ProjectWindowState
  let sessions: SessionSidebar
  let files: FileSidebar
  let triggers: TriggerSidebar
  let library: LibrarySidebar
  let servers: ServerSidebar
  let search = SearchSidebar()
  private(set) var kind: SidebarKind = .sessions
  /// The kinds the picker has a segment for, in its order.
  private var segments: [SidebarKind] = []
  var onVisibleKindChange: (SidebarKind?) -> Void = { _ in }
  private var isShown = false
  private var activation: SidebarActivation?
  var visibleKind: SidebarKind? { activation?.kind }
  private let picker = NSSegmentedControl()
  /// Small picker and filter controls, as the sidebar window shows them.
  var isCompact = false {
    didSet {
      guard isCompact != oldValue, isViewLoaded else { return }

      sizeControls()
    }
  }
  private let filterBar = SidebarFilterBar(newTitle: String(localized: .Shared.conversationNew), action: #selector(ProjectWindowController.newConversation(_:)))
  /// Where the lists go: down to the filter bar, or to the bottom edge while the bar is hidden.
  private let lists = NSLayoutGuide()
  private lazy var listsAboveBar = lists.bottomAnchor.constraint(equalTo: filterBar.topAnchor)
  private lazy var listsToEdge = lists.bottomAnchor.constraint(equalTo: view.bottomAnchor)

  init(window: ProjectWindowState, sessions: SessionSidebar, files: FileSidebar, triggers: TriggerSidebar, library: LibrarySidebar, servers: ServerSidebar) {
    self.window = window
    self.sessions = sessions
    self.files = files
    self.triggers = triggers
    self.library = library
    self.servers = servers
    super.init(nibName: nil, bundle: nil)

    if let saved = window.sidebarList.flatMap(SidebarKind.init(rawValue:)) { kind = saved }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarContainer is built in code") }

  override func loadView() {
    view = NSView()
    picker.trackingMode = .selectOne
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
    sizeControls()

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
    keepCurrent(self) { $0.followLists() }
  }

  private func sizeControls() {
    picker.controlSize = isCompact ? .small : .regular
    picker.font = .systemFont(ofSize: NSFont.systemFontSize(for: picker.controlSize))
    filterBar.controlSize = isCompact ? .small : .large
    search.isCompact = isCompact
  }

  private func rebuildPicker() {
    picker.segmentCount = segments.count

    for (index, kind) in segments.enumerated() {
      picker.setImage(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: kind.title), forSegment: index)
      picker.setToolTip(withShortcut(kind.title, #selector(ProjectSplitController.showSidebarKind(_:)), tag: kind.tag), forSegment: index)
    }

    picker.selectedSegment = segments.firstIndex(of: kind) ?? -1
  }

  /// The lists the user has not hidden. One always stays, so the picker is never empty.
  private func visibleKinds() -> [SidebarKind] {
    let hidden = SidebarSettings.shared.hiddenLists
    let visible = SidebarKind.allCases.filter { !hidden.contains($0.rawValue) }

    return visible.isEmpty ? [.sessions] : visible
  }

  /// Keeps the picker to the lists that are not hidden, and leaves a list once it is hidden.
  private func followLists() {
    segments = visibleKinds()
    rebuildPicker()

    if SidebarSettings.shared.hiddenLists.contains(kind.rawValue), let first = segments.first { select(first) }
  }

  // MARK: Picker menu

  func menuNeedsUpdate(_ menu: NSMenu) {
    let hidden = SidebarSettings.shared.hiddenLists
    let visible = visibleKinds()

    menu.removeAllItems()

    for kind in SidebarKind.allCases {
      let item = NSMenuItem(title: kind.title, action: #selector(toggleShown(_:)), keyEquivalent: "")
      let shown = !hidden.contains(kind.rawValue)

      item.target = self
      item.representedObject = kind.rawValue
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

  private func list(_ kind: SidebarKind) -> SidebarList {
    switch kind {
    case .sessions: sessions
    case .files: files
    case .run: servers
    case .triggers: triggers
    case .library: library
    case .search: search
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
    SidebarSettings.shared.hiddenLists.remove(kind.rawValue)
    select(kind)
    focus()
  }

  private func select(_ kind: SidebarKind) {
    self.kind = kind
    window.sidebarList = kind.rawValue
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
    showFilterBar(content != nil && window.showsFilterBar)
    child.activate(activation)
    guard let content else { return }

    if let new = content.new {
      filterBar.setNew(title: new.title, action: new.action, target: new.target)
    } else {
      filterBar.hideNew()
    }

    filterBar.show(query: child.query, sortMenu: content.sortMenu, accessory: content.accessory, filterState: content.filterState)
  }

  /// Clears the conversations filter, which hides empty folders, so a folder just made has a row to edit.
  func clearConversationFilter() {
    guard !sessions.query.isEmpty else { return }

    sessions.query = ""
    if kind == .sessions { filterBar.field.stringValue = "" }
  }

  /// Hiding the bar also clears every query, so no hidden search narrows a list.
  private func followFilterBar() {
    let shows = window.showsFilterBar
    showFilterBar(shows && list(kind).barContent != nil)
    guard !shows else { return }

    let filtered = SidebarKind.allCases.map(list).filter { !$0.query.isEmpty }
    guard !filtered.isEmpty else { return }

    filterBar.field.stringValue = ""

    for narrowed in filtered { narrowed.query = "" }
  }
}
