import AppKit
import ConversationKit
import TheseusCore

/// A project window's sidebar: a segmented control picking among sessions, files, triggers, memories, skills, artifacts, servers and
/// tasks and search results, over a stack of the picked lists, each over its own filter bar. Any number of lists stack, parted by
/// dividers that drag, in the picker's order; one always stays. The stack, its lists' heights and the filter bars are the window's
/// own, saved with it.
/// Each list keeps its own filter text; the Run and Search lists have no filter bar: launch.json's servers and tasks.json's tasks come
/// in handfuls, and the toolbar's search field is Search's query. The picker's context menu hides any list from it, in every window.
final class SidebarContainer: NSViewController, NSMenuDelegate {
  private unowned let window: ProjectWindowState
  let sessions: SessionSidebar
  let files: FileSidebar
  let triggers: TriggerSidebar
  let memories: MemorySidebar
  let skills: SkillsSidebar
  let artifacts: ArtifactsSidebar
  let servers: ServerSidebar
  let search = SearchSidebar()
  /// The lists in the stack.
  private(set) var kinds: Set<SidebarKind> = [.sessions]
  /// The list shown by name last, which takes the keyboard with the sidebar.
  private var front = SidebarKind.sessions
  /// The kinds the picker has a segment for, in its order.
  private var segments: [SidebarKind] = []
  var onShownKindsChange: (Set<SidebarKind>) -> Void = { _ in }
  private var isShown = false
  /// The lists on screen: the stack, while the sidebar shows.
  var shownKinds: Set<SidebarKind> { isShown ? kinds : [] }
  private var ordered: [SidebarKind] { SidebarKind.allCases.filter(kinds.contains) }
  private let picker = NSSegmentedControl()
  private let stack = SidebarStack()
  private var panes: [SidebarKind: SidebarPane] = [:]

  init(window: ProjectWindowState, sessions: SessionSidebar, files: FileSidebar, triggers: TriggerSidebar, memories: MemorySidebar, skills: SkillsSidebar, artifacts: ArtifactsSidebar, servers: ServerSidebar) {
    self.window = window
    self.sessions = sessions
    self.files = files
    self.triggers = triggers
    self.memories = memories
    self.skills = skills
    self.artifacts = artifacts
    self.servers = servers
    super.init(nibName: nil, bundle: nil)

    let saved = Set(window.sidebarLists.compactMap(SidebarKind.init(rawValue:)))
    guard !saved.isEmpty else { return }

    kinds = saved
    front = ordered[0]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarContainer is built in code") }

  override func loadView() {
    view = NSView()
    picker.trackingMode = .selectAny
    picker.font = .systemFont(ofSize: NSFont.systemFontSize(for: .regular))
    picker.segmentDistribution = .fillEqually
    picker.borderShape = .capsule
    picker.target = self
    picker.action = #selector(pick(_:))
    picker.translatesAutoresizingMaskIntoConstraints = false
    picker.menu = NSMenu()
    picker.menu?.delegate = self
    picker.menu?.autoenablesItems = false
    segments = visibleKinds()
    rebuildPicker()

    stack.splitView.isVertical = false
    stack.splitView.dividerStyle = .thin
    stack.onResize = { [unowned self] in saveHeights() }
    // A height for the saved shares to divide before the sidebar has its own, which then scales them.
    stack.view.frame.size.height = 1000
    addChild(stack)
    stack.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(picker)
    view.addSubview(stack.view)

    NSLayoutConstraint.activate([
      picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
      picker.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
      picker.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
      stack.view.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8),
      stack.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      stack.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      stack.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    ])
    restack()
    keepCurrent(self) { $0.followLists() }
  }

  private func rebuildPicker() {
    picker.segmentCount = segments.count

    for (index, kind) in segments.enumerated() {
      picker.setImage(NSImage(systemSymbolName: kind.symbol, accessibilityDescription: kind.title), forSegment: index)
      picker.setToolTip(withShortcut(kind.title, #selector(ProjectSplitController.showSidebarKind(_:)), tag: kind.tag), forSegment: index)
    }

    selectSegments()
  }

  private func selectSegments() {
    for (index, kind) in segments.enumerated() { picker.setSelected(kinds.contains(kind), forSegment: index) }
  }

  /// The lists the user has not hidden. One always stays, so the picker is never empty.
  private func visibleKinds() -> [SidebarKind] {
    let hidden = SidebarSettings.shared.hiddenLists
    let visible = SidebarKind.allCases.filter { !hidden.contains($0.rawValue) }

    return visible.isEmpty ? [.sessions] : visible
  }

  /// Keeps the picker to the lists that are not hidden, and takes a list off the stack once it is hidden.
  private func followLists() {
    segments = visibleKinds()
    rebuildPicker()
    let kept = kinds.intersection(segments)
    guard kept != kinds else { return }

    setKinds(kept.isEmpty ? [segments[0]] : kept)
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
    case .artifacts: artifacts
    case .search: search
    case .memories: memories
    case .skills: skills
    }
  }

  private func pane(_ kind: SidebarKind) -> SidebarPane {
    if let pane = panes[kind] { return pane }

    let pane = SidebarPane(kind, list: list(kind), window: window)
    panes[kind] = pane
    return pane
  }

  /// A click adds the segment's list to the stack or takes it off; with Option, it leaves that list alone in the stack.
  @objc private func pick(_ sender: NSSegmentedControl) {
    let picked = Set(segments.indices.filter(sender.isSelected(forSegment:)).map { segments[$0] })
    let clicked = picked.symmetricDifference(kinds).first

    if let clicked, NSApp.currentEvent?.modifierFlags.contains(.option) == true {
      setKinds([clicked])
    } else {
      setKinds(picked.isEmpty ? kinds : picked)
    }

    guard let clicked, kinds.contains(clicked) else { return }

    front = clicked
    focus()
  }

  func setShown(_ shown: Bool) {
    guard isShown != shown else { return }

    loadViewIfNeeded()
    isShown = shown
    restack()
  }

  /// Adds `kind`'s list to the stack and moves the keyboard to it. A hidden list asked for by name gets its segment back.
  func show(_ kind: SidebarKind) {
    SidebarSettings.shared.hiddenLists.remove(kind.rawValue)
    setKinds(kinds.union([kind]))
    front = kind
    focus()
  }

  /// Takes `kind`'s list off the stack, unless it is the only one there.
  func hide(_ kind: SidebarKind) {
    guard kinds.count > 1 else { return }

    setKinds(kinds.subtracting([kind]))
  }

  /// `kind`'s list has the keyboard. A window that is not key keeps its first responder, so the list counts only in the key window.
  func holdsKeyboard(_ kind: SidebarKind) -> Bool { panes[kind]?.holdsFirstResponder == true && view.window?.isKeyWindow == true }

  /// The keyboard stays in the sidebar when its list leaves the stack.
  private func setKinds(_ next: Set<SidebarKind>) {
    let losesKeyboard = kinds.subtracting(next).contains { panes[$0]?.holdsFirstResponder == true }
    kinds = next

    if !kinds.contains(front) { front = ordered[0] }

    let keys = ordered.map(\.rawValue)

    if window.sidebarLists != keys { window.sidebarLists = keys }

    guard isViewLoaded else { return }

    restack()

    if losesKeyboard { focus() }
  }

  func focus() {
    guard isShown else { return }

    list(front).focus()
  }

  /// Brings the stack in line with `kinds`, in the picker's order, and starts or ends each list's work.
  private func restack() {
    for item in stack.splitViewItems {
      guard let pane = item.viewController as? SidebarPane, !kinds.contains(pane.kind) else { continue }

      pane.setShown(false)
      stack.removeSplitViewItem(item)
    }

    for (index, kind) in ordered.enumerated() {
      let pane = pane(kind)

      if pane.parent == nil {
        pane.view.frame.size.height = startHeight(kind)
        let item = NSSplitViewItem(viewController: pane)
        item.minimumThickness = SidebarPane.minimumHeight
        stack.insertSplitViewItem(item, at: index)
      }

      pane.setShown(isShown)
    }

    selectSegments()
    onShownKindsChange(shownKinds)
  }

  /// The height a list's view joins the stack at, which the split view sizes its item from: its saved share before the sidebar is on
  /// screen, so the heights come back as they were, and after that the average of the lists there.
  private func startHeight(_ kind: SidebarKind) -> CGFloat {
    let heights = stack.splitViewItems.map(\.viewController.view.frame.height)
    guard view.window != nil, !heights.isEmpty else { return (window.sidebarHeights[kind.rawValue] ?? 1 / Double(kinds.count)) * stack.splitView.bounds.height }

    return heights.reduce(0, +) / CGFloat(heights.count)
  }

  /// Keeps each stacked list's share of the stack's height, to the hundredth, so a window resize that keeps the shares saves nothing.
  private func saveHeights() {
    let stacked = stack.splitViewItems.compactMap { $0.viewController as? SidebarPane }
    let total = stacked.map(\.view.frame.height).reduce(0, +)
    guard isShown, stack.splitView.bounds.height > 0, total > 0 else { return }

    let heights = Dictionary(uniqueKeysWithValues: stacked.map { ($0.kind.rawValue, Double(($0.view.frame.height / total * 100).rounded() / 100)) })

    if window.sidebarHeights != heights { window.sidebarHeights = heights }
  }

  /// Clears the conversations filter, which hides empty folders, so a folder just made has a row to edit.
  func clearConversationFilter() {
    guard !sessions.query.isEmpty else { return }

    pane(.sessions).clearQuery()
  }
}

/// The stack's split view, which reports each resize of its lists.
private final class SidebarStack: NSSplitViewController {
  var onResize: () -> Void = {}

  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)
    onResize()
  }
}
