import AppKit
import ConversationKit
import TheseusCore

/// A project window's sidebar: a segmented control picking sessions, files, library, triggers, servers and tasks or search results, as
/// Xcode picks its navigators, over the chosen list and its filter bar. The choice is the window's own, saved with it. The picker's context
/// menu hides any list from it, in every window. The container keeps every list's pane, also while Single Window Mode is off and the lists
/// show in windows of their own.
final class SidebarContainer: NSViewController, NSMenuDelegate {
  private unowned let window: ProjectWindowState
  let sessions: SessionSidebar
  let files: FileSidebar
  let triggers: TriggerSidebar
  let library: LibrarySidebar
  let search = SearchSidebar()
  private let panes: [SidebarKind: SidebarPane]
  private(set) var kind: SidebarKind = .sessions
  /// The kinds the picker has a segment for, in its order.
  private var segments: [SidebarKind] = []
  /// The column is open.
  private(set) var isShown = false
  /// The lists the window's project can show, whether or not the user hid them: all but Run in a project made by name alone.
  private var offered: [SidebarKind] { SidebarKind.allCases.filter { $0 != .run || !window.isFolderless } }
  private let picker = NSSegmentedControl()

  init(window: ProjectWindowState, sessions: SessionSidebar, files: FileSidebar, triggers: TriggerSidebar, library: LibrarySidebar, servers: ServerSidebar) {
    self.window = window
    self.sessions = sessions
    self.files = files
    self.triggers = triggers
    self.library = library
    let lists: [SidebarKind: SidebarList] = [.sessions: sessions, .files: files, .run: servers, .library: library, .triggers: triggers, .search: search]
    panes = Dictionary(uniqueKeysWithValues: lists.map { ($0, SidebarPane($0, list: $1, window: window)) })
    super.init(nibName: nil, bundle: nil)

    if let saved = window.sidebarList.flatMap(SidebarKind.init(rawValue:)), offered.contains(saved) { kind = saved }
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
    view.addSubview(picker)

    NSLayoutConstraint.activate([
      picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
      picker.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
      picker.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8)
    ])
    showKind()
    keepCurrent(self) { $0.followLists() }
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
    let visible = offered.filter { !hidden.contains($0.rawValue) }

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

    for kind in offered {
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

  // MARK: Lists

  /// `kind`'s list with its filter bar, wherever it shows.
  func pane(_ kind: SidebarKind) -> SidebarPane {
    guard let pane = panes[kind] else { preconditionFailure("The sidebar has no \(kind) list") }

    return pane
  }

  /// `responder` is in the sidebar or one of its lists, wherever it shows.
  func holds(_ responder: NSResponder?) -> Bool {
    guard let view = responder as? NSView else { return false }

    return (isViewLoaded && view.isDescendant(of: self.view)) || panes.values.contains { $0.isViewLoaded && view.isDescendant(of: $0.view) }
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
    guard offered.contains(kind) else { return }

    SidebarSettings.shared.hiddenLists.remove(kind.rawValue)
    select(kind)
    pane(kind).list.focus()
  }

  private func select(_ kind: SidebarKind) {
    self.kind = kind
    window.sidebarList = kind.rawValue
    guard isViewLoaded else { return }

    showKind()
  }

  private func showKind() {
    let picked = pane(kind)
    picker.selectedSegment = segments.firstIndex(of: kind) ?? -1

    for pane in panes.values where pane !== picked && pane.parent === self {
      pane.setShown(false)
      pane.view.isHidden = true
    }

    if isShown, picked.parent !== self { picked.move(to: self, below: picker.bottomAnchor, spacing: 8, isCompact: false) }

    guard picked.parent === self else { return }

    picked.view.isHidden = !isShown
    picked.setShown(isShown)
  }

  /// Clears the conversations filter, which hides empty folders, so a folder just made has a row to edit.
  func clearConversationFilter() {
    guard !sessions.query.isEmpty else { return }

    pane(.sessions).clearQuery()
  }
}
