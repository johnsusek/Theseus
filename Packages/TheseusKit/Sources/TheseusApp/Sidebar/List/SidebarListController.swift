import AppKit
import TheseusCore
import TheseusUI

/// Where a list's rows find their pins, in the state of the list's `linkProject`, and the app-wide bookmarks.
typealias SidebarLinks = (projects: ProjectStates, bookmarks: BookmarkStore)

/// How a sidebar list's headers hold their rows.
enum SidebarHeaderStyle {
  /// Rows nest under the header, which the user closes and opens; a closed header stays closed across reloads.
  case collapsible
  /// Rows nest under the header, which stays open and shows no disclosure control.
  case open
  /// The header is a row of its own above its rows.
  case flat
}

/// What opens a sidebar list's row.
struct SidebarOpenGestures: OptionSet {
  let rawValue: Int

  static let doubleClick = SidebarOpenGestures(rawValue: 1 << 0)
  static let selectionChange = SidebarOpenGestures(rawValue: 1 << 1)
  static let returnKey = SidebarOpenGestures(rawValue: 1 << 2)
  /// A single click on the row already selected.
  static let clickSelected = SidebarOpenGestures(rawValue: 1 << 3)
  /// How every list but Run opens a row, as Xcode's navigators do: arrow keys open the row they land on.
  static let selection: SidebarOpenGestures = [.selectionChange, .returnKey, .clickSelected]
}

/// A sidebar list of `Row`s in sections, as a subclass describes them. The controller owns the outline, its scroll view and the centered
/// empty label, keeps one outline item per row id across reloads, remembers which headers the user closed and which rows the user opened,
/// keeps the selection through a reload, and makes the header cells. A subclass overrides `sections()`, `cell(for:shown:)`, and as it
/// needs them `children(of:)`, `lines(of:)`, `menuItems(for:)`, `open(_:)`, `canSelect(_:)`, `didToggle(_:isOpen:)` and
/// `typeSelectTitle(of:)`, and calls `relist()` when its rows change. Given `SidebarLinks` and a `linkProject`, rows that are
/// `SidebarRow`s list under Pinned in pin order when pinned, show their bookmark badge, and give their links to `selectedLinks` and
/// `linkItems(for:)`.
class SidebarListController<Row>: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
  /// Rows under an optional header. A section without rows is left out.
  struct Section {
    var header: String?
    var rows: [Row]

    init(_ header: String? = nil, rows: [Row]) {
      self.header = header
      self.rows = rows
    }
  }

  /// One row's outline item, kept by the row's id so the outline sees the same object across reloads.
  private final class Item {
    let id: AnyHashable
    var row: Row

    init(_ id: AnyHashable, _ row: Row) {
      self.id = id
      self.row = row
    }
  }

  let outline = SidebarListOutline()
  private let scroll: NSScrollView
  private let empty: NSTextField
  private let label: String
  private let headerStyle: SidebarHeaderStyle
  private let opensOn: SidebarOpenGestures
  private let reopens: Bool
  private let rowSize: NSTableView.RowSizeStyle
  private let above: NSView?
  private let below: NSView?
  private let id: (Row) -> AnyHashable
  private let links: SidebarLinks?
  /// The project's pins, by `pinKey`, when the rows were last listed.
  private var listedPins: [String] = []
  private var top: [AnyObject] = []
  private var nested: [ObjectIdentifier: [AnyObject]] = [:]
  private var items: [AnyHashable: Item] = [:]
  private var headers: [String: SidebarHeader] = [:]
  /// Headers the user closed, by title.
  private var collapsed: Set<String> = []
  /// Rows the user opened, by id.
  private var opened: Set<AnyHashable> = []
  /// The row to select once it lists.
  private var pending: AnyHashable?
  private var isReloading = false

  /// Shows the centered empty label.
  var showsEmpty = false {
    didSet { empty.isHidden = !showsEmpty }
  }
  /// Text from the filter bar, which `sections()` narrows the rows by; a list without the bar leaves it empty.
  var query = "" {
    didSet { if query != oldValue { relist() } }
  }

  /// `label` names the list for VoiceOver, `empty` is the line shown while `showsEmpty`, and `id` tells rows apart across reloads.
  /// `reopens` opens every header and every row with children again on each relist, as a list of results does. `rowSize` is the
  /// outline's row size style, which sets its row height. `above` and `below` sit across the list's width over and under the rows, with
  /// any insets they need of their own. `links` holds the pins and bookmarks of rows with links.
  init<Key: Hashable>(label: String, empty: String, headers: SidebarHeaderStyle = .collapsible, opensOn: SidebarOpenGestures, reopens: Bool = false, rowSize: NSTableView.RowSizeStyle = .default, above: NSView? = nil, below: NSView? = nil, links: SidebarLinks? = nil, id: @escaping (Row) -> Key) {
    self.label = label
    self.links = links
    self.empty = NSTextField(labelWithString: empty)
    headerStyle = headers
    self.opensOn = opensOn
    self.reopens = reopens
    self.rowSize = rowSize
    self.above = above
    self.below = below
    self.id = { AnyHashable(id($0)) }
    scroll = outline.sidebarScrollView()
    super.init(nibName: nil, bundle: nil)
    self.empty.isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SidebarListController is built in code") }

  override func loadView() {
    outline.configureSidebar(column: "row", for: self, label: label)
    outline.backgroundColor = .clear
    outline.rowSizeStyle = rowSize
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    outline.target = self

    if opensOn.contains(.doubleClick) { outline.doubleAction = #selector(openClicked(_:)) }

    if opensOn.contains(.returnKey) { outline.onReturn = { [unowned self] in openSelected() } }

    if opensOn.contains(.clickSelected) { outline.onClickSelected = { [unowned self] in openSelected() } }

    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    let root = NSView()

    for view in [above, scroll, below, empty].compactMap({ $0 }) {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    for view in [above, scroll, below].compactMap({ $0 }) {
      view.leadingAnchor.constraint(equalTo: root.leadingAnchor).isActive = true
      view.trailingAnchor.constraint(equalTo: root.trailingAnchor).isActive = true
    }

    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: above?.bottomAnchor ?? root.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: below?.topAnchor ?? root.bottomAnchor),
      empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    above?.topAnchor.constraint(equalTo: root.topAnchor).isActive = true
    below?.bottomAnchor.constraint(equalTo: root.bottomAnchor).isActive = true
    view = root
    // A list may set its rows before its view loads, so the first relist happens here.
    relist()
  }

  // MARK: What a list overrides

  /// The rows to list, in order.
  func sections() -> [Section] { [] }

  /// The rows listed under `row`, which the user opens and closes; an opened row stays open across reloads.
  func children(of row: Row) -> [Row] { [] }

  /// The view for `row`. `shown` is the view the row shows now when `refreshCells()` updates it in place; else it is nil and the list
  /// makes or reuses one, such as `outline.rowCell(_:)`.
  func cell(for row: Row, shown: NSView?) -> NSView? { nil }

  /// The lines of text `row` shows, which set its height by the row cell's rule.
  func lines(of row: Row) -> Int { 1 }

  /// The context menu's items for `row`.
  func menuItems(for row: Row) -> [NSMenuItem] { [] }

  /// Opens `row` on the gestures the list was made with.
  func open(_ row: Row) {}

  /// Whether `row` can be selected; headers never can.
  func canSelect(_ row: Row) -> Bool { true }

  /// The user opened or closed `row`. A reload or `setOpen(_:where:)` opening or closing it does not call this.
  func didToggle(_ row: Row, isOpen: Bool) {}

  /// What typing a row's first letters matches, or nil to leave the row out.
  func typeSelectTitle(of row: Row) -> String? { nil }

  /// The project the rows' links belong to; nil leaves the rows without links.
  var linkProject: URL? { nil }

  // MARK: What a list calls

  /// The row at outline row `index`, nil for a header or no row.
  func row(at index: Int) -> Row? { index < 0 ? nil : (outline.item(atRow: index) as? Item)?.row }

  /// The row an outline item stands for, such as the one an expand or collapse notification names; nil for a header.
  func row(forItem item: Any?) -> Row? { (item as? Item)?.row }

  var selectedRows: [Row] { outline.selectedRowIndexes.compactMap { row(at: $0) } }

  /// Moves the keyboard into the rows.
  func focus() { view.window?.makeFirstResponder(outline) }

  /// The selected rows' links, which Pin and Add Bookmark act on in a list that is a `LinkSource`.
  var selectedLinks: [ItemLink] {
    guard let project = linkProject else { return [] }

    return selectedRows.compactMap { ($0 as? any SidebarRow)?.link(in: project) }
  }

  /// Pin and Add Bookmark for `row`, aimed at `target` or up the responder chain; none for a row without a link.
  func linkItems(for row: Row, target: AnyObject? = nil) -> [NSMenuItem] {
    guard let project = linkProject, let link = (row as? any SidebarRow)?.link(in: project) else { return [] }

    return linkMenuItems([link], target: target)
  }

  /// Lists the rows again when the project's pins change, sliding them when `animated`, and shows the bookmark badges again when the
  /// bookmarks change, while `activation` lasts.
  func followLinks(_ activation: SidebarActivation, animated: Bool = false) {
    keepCurrent(activation) { [weak self] _ in
      guard let self, let links else { return }

      _ = links.bookmarks.bookmarks
      guard pinKeys() == listedPins else { return relist(animated: animated) }

      refreshCells()
    }
  }

  /// The pins of `linkProject`, which Pin writes to, by `pinKey`, in pin order.
  private func pinKeys() -> [String] {
    guard let links, let project = linkProject else { return [] }

    return links.projects.state(of: project).pins.map { ItemLink.pinKey($0.kind, $0.key) }
  }

  /// `sections` with the pinned rows taken out to a Pinned section on top, in pin order. While Pinned shows, a section without a header
  /// takes the list's name.
  func pinning(_ sections: [Section]) -> [Section] {
    guard links != nil else { return sections }

    listedPins = pinKeys()
    let key = { (row: Row) in (row as? any SidebarRow)?.pinKey ?? "" }
    let split = pinnedFirst(sections.flatMap(\.rows), pinned: listedPins, key: key)
    guard !split.pinned.isEmpty else { return sections }

    let pinned = Set(listedPins)
    return [Section(String(localized: SidebarSection.pinnedTitle), rows: split.pinned)] + sections.map { Section($0.header ?? label, rows: $0.rows.filter { !pinned.contains(key($0)) }) }
  }

  /// Shows whether `row`'s thing is bookmarked in its cell.
  private func showBookmark(of row: Row, in view: NSView?) {
    guard let cell = view as? SidebarRowCell, let links, let project = linkProject, let linked = row as? any SidebarRow else { return }

    cell.bookmark.isBookmarked = links.bookmarks.isBookmarked(linked, in: project)
  }

  /// Selects and shows the row with `id` without opening it, in place of any row an earlier call waits for. A row not shown yet is
  /// selected once it shows when `waits`, else left. Returns whether the row shows selected now.
  @discardableResult
  func select(_ id: some Hashable, waits: Bool) -> Bool {
    let key = AnyHashable(id)
    pending = nil
    var index = -1

    if let item = items[key] { index = outline.row(forItem: item) }

    guard index >= 0 else {
      guard waits else { return false }

      pending = key
      relist()
      return pending == nil
    }

    let wasReloading = isReloading
    isReloading = true
    outline.selectRowIndexes([index], byExtendingSelection: false)
    isReloading = wasReloading
    outline.scrollRowToVisible(index)
    return true
  }

  /// Opens or closes every listed row that `matches` and has children, and remembers that as the user's choice.
  func setOpen(_ open: Bool, where matches: (Row) -> Bool) {
    let wasReloading = isReloading
    isReloading = true
    defer { isReloading = wasReloading }

    for item in items.values where matches(item.row) && nested[ObjectIdentifier(item)] != nil {
      if open {
        outline.expandItem(item)
        opened.insert(item.id)
      } else {
        outline.collapseItem(item)
        opened.remove(item.id)
      }
    }
  }

  /// Rebuilds the rows from `sections()`, keeping the selection, or deselecting when the selected row is gone; a reload never opens a
  /// row. `animated` fades rows in and out where the list had rows before; otherwise the outline reloads at once.
  func relist(animated: Bool = false) {
    guard isViewLoaded else { return }

    let current = (outline.item(atRow: outline.selectedRow) as? Item)?.id
    let oldTop = top
    let oldNested = nested
    var kept: [AnyHashable: Item] = [:]
    var newTop: [AnyObject] = []
    var newNested: [ObjectIdentifier: [AnyObject]] = [:]
    var newHeaders: [String: SidebarHeader] = [:]

    func item(for row: Row) -> Item {
      let key = id(row)
      var item = items[key] ?? Item(key, row)

      if kept[key] == nil {
        kept[key] = item
      } else {
        // A second row with an id already listed gets an item of its own, since the outline cannot show one item twice.
        item = Item(key, row)
      }

      item.row = row
      let children = children(of: row).map(item(for:))

      if !children.isEmpty { newNested[ObjectIdentifier(item)] = children }

      return item
    }

    for section in pinning(sections()) where !section.rows.isEmpty {
      let rows = section.rows.map(item(for:))

      guard let title = section.header else {
        newTop += rows as [AnyObject]
        continue
      }

      var header = headers[title] ?? SidebarHeader(title)

      if newHeaders[title] == nil {
        newHeaders[title] = header
      } else {
        // A second section with a title already listed gets a header of its own, as a second row with a listed id does.
        header = SidebarHeader(title)
      }

      newTop.append(header)

      if headerStyle == .flat {
        newTop += rows as [AnyObject]
      } else {
        newNested[ObjectIdentifier(header)] = rows
      }
    }

    items = kept
    headers = newHeaders
    let wasReloading = isReloading
    isReloading = true
    defer { isReloading = wasReloading }

    if animated, !oldTop.isEmpty {
      let oldChildren = { (parent: AnyObject?) -> [AnyObject] in
        guard let parent else { return oldTop }

        return oldNested[ObjectIdentifier(parent)] ?? []
      }
      let newChildren = { (parent: AnyObject?) -> [AnyObject] in
        guard let parent else { return newTop }

        return newNested[ObjectIdentifier(parent)] ?? []
      }
      outline.animateChildren(of: nil, oldChildren: oldChildren, newChildren: newChildren) {
        top = newTop
        nested = newNested
      }
      refreshCells()
    } else {
      top = newTop
      nested = newNested
      outline.reloadData()
    }

    if reopens {
      outline.expandItem(nil, expandChildren: true)
    } else {
      for case let header as SidebarHeader in top where headerStyle == .open || !collapsed.contains(header.title) { outline.expandItem(header) }

      for item in kept.values where opened.contains(item.id) { outline.expandItem(item) }
    }

    // A row waited for that lists but does not show yet, under a closed header, keeps waiting and leaves the selection as it is.
    var index = -1

    if let pending, let waited = kept[pending] { index = outline.row(forItem: waited) }

    let showsWaited = index >= 0

    if !showsWaited, let current, let selected = kept[current] { index = outline.row(forItem: selected) }

    // A reload keeps the selected row's index, which may now be another row's.
    guard index >= 0 else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([index], byExtendingSelection: false)

    guard showsWaited else { return }

    outline.scrollRowToVisible(index)
    pending = nil
  }

  /// Shows each visible row's current state in the cell it has, without making new cells.
  func refreshCells() {
    guard isViewLoaded else { return }

    for index in 0..<outline.numberOfRows {
      guard let row = row(at: index), let view = outline.view(atColumn: 0, row: index, makeIfNecessary: false) else { continue }

      showBookmark(of: row, in: cell(for: row, shown: view))
    }
  }

  @objc private func openClicked(_ sender: Any?) {
    guard let row = row(at: outline.clickedRow) else { return }

    open(row)
  }

  private func openSelected() {
    guard let row = row(at: outline.selectedRow) else { return }

    open(row)
  }

  // MARK: Menu

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    guard let row = row(at: outline.clickedRow) else { return }

    menu.items = menuItems(for: row)
  }

  // MARK: Outline

  private func outlineChildren(_ item: Any?) -> [AnyObject] {
    guard let item else { return top }

    return nested[ObjectIdentifier(item as AnyObject)] ?? []
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { outlineChildren(item).count }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { outlineChildren(item)[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { !outlineChildren(item).isEmpty }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { !(item is SidebarHeader && headerStyle == .open) }

  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
    guard let row = row(forItem: item) else { return false }

    return canSelect(row)
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    guard let item = item as? Item else { return SidebarHeaderCell.height }

    return SidebarRowCell.height(lines: lines(of: item.row), in: outlineView)
  }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? Item).flatMap { typeSelectTitle(of: $0.row) } }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader { return outlineView.headerCell(header.title) }

    guard let item = item as? Item else { return nil }

    let view = cell(for: item.row, shown: nil)
    showBookmark(of: item.row, in: view)
    return view
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]

    if let header = item as? SidebarHeader { collapsed.remove(header.title) }

    guard let item = item as? Item else { return }

    opened.insert(item.id)
    didToggle(item.row, isOpen: true)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading else { return }

    let item = notification.userInfo?["NSObject"]

    if let header = item as? SidebarHeader { collapsed.insert(header.title) }

    guard let item = item as? Item else { return }

    opened.remove(item.id)
    didToggle(item.row, isOpen: false)
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading, opensOn.contains(.selectionChange) else { return }

    openSelected()
  }
}
