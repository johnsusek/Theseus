import AppKit
import ClaudeWorkspace
import FolderKit
import TheseusCore
import TheseusUI

/// A memory's sidebar row. One object per file, so the outline sees the same item across reloads.
private final class MemoryRow {
  var memory: Memory

  init(_ memory: Memory) { self.memory = memory }
}

/// A project window's memories list: each file of the project's Claude memory, reloaded when the folder changes, narrowed by the filter text and
/// sorted and grouped as the bar's menu picks. A click shows the file; a memory whose conversation is still around links to it.
final class MemorySidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuItemValidation, NSMenuDelegate {
  enum Order: Int, CaseIterable { case name, modified }
  enum Grouping: Int, CaseIterable { case none, type }

  var onSelect: (URL) -> Void = { _ in }
  var onOpenSession: (Session) -> Void = { _ in }
  /// The session for an id, nil when its transcript is gone.
  var session: (String) -> Session? = { _ in nil }
  /// Text from the filter field; only memories whose name or description contains it list.
  var query = "" {
    didSet { if query != oldValue { relist() } }
  }
  let outline = NSOutlineView()
  private let folder: URL
  private let projects: URL
  private let empty = NSTextField(labelWithString: String(localized: .memoriesEmpty))
  private var all: [Memory] = []
  private var order = Order(rawValue: UserDefaults.standard.integer(forKey: "MemorySidebarOrder")) ?? .name {
    didSet {
      UserDefaults.standard.set(order.rawValue, forKey: "MemorySidebarOrder")
      relist()
    }
  }
  private var grouping = Grouping(rawValue: UserDefaults.standard.integer(forKey: "MemorySidebarGrouping")) ?? .none {
    didSet {
      UserDefaults.standard.set(grouping.rawValue, forKey: "MemorySidebarGrouping")
      relist()
    }
  }
  /// The top-level rows: type headers, or memories when the list is not grouped.
  private var rows: [AnyObject] = []
  private var nested: [ObjectIdentifier: [MemoryRow]] = [:]
  private var memoryRows: [URL: MemoryRow] = [:]
  private var headers: [String: SidebarHeader] = [:]
  /// Headers the user closed, by title.
  private var collapsed: Set<String> = []
  private var isReloading = false
  private var watch: Task<Void, Never>?
  private let undoStack = UndoManager()

  init(project: URL, projects: URL) {
    folder = Memory.folder(of: project, in: projects)
    self.projects = projects
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("MemorySidebar is built in code") }

  isolated deinit { watch?.cancel() }

  override func loadView() {
    outline.configureSidebar(column: "memory", for: self, label: String(localized: .sidebarMemories))
    outline.backgroundColor = .clear
    outline.rowSizeStyle = .default
    outline.target = self
    outline.action = #selector(clickRow(_:))
    outline.menu = NSMenu()
    outline.menu?.delegate = self
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    empty.isHidden = true

    let scroll = outline.sidebarScrollView()
    let root = NSView()

    for view in [scroll, empty] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: root.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = root
  }

  func activate() {
    guard watch == nil else { return }

    refreshCells()
    watch = Task { [weak self, folder, projects] in
      for await _ in treeChanges(in: projects, matching: folder) {
        guard !Task.isCancelled else { return }

        let memories = await Task.detached { Memory.all(in: folder) }.value
        guard !Task.isCancelled else { return }

        self?.show(memories)
      }
    }
  }

  func deactivate() {
    watch?.cancel()
    watch = nil
  }

  /// Sort By and Group By, for the filter bar.
  var sortMenu: NSMenu {
    let item = { (title: String, action: Selector, tag: Int) in
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.tag = tag
      item.target = self
      return item
    }
    let menu = NSMenu(title: String(localized: .sidebarSortAndGroup))
    menu.items = [.sectionHeader(title: String(localized: .menuViewSortBy)), item(String(localized: .memoriesOrderName), #selector(sortBy(_:)), Order.name.rawValue), item(String(localized: .memoriesOrderModified), #selector(sortBy(_:)), Order.modified.rawValue), .separator(),
      .sectionHeader(title: String(localized: .menuViewGroupBy)), item(SidebarStyle.Grouping.none.title, #selector(groupBy(_:)), Grouping.none.rawValue), item(String(localized: .memoriesGroupingType), #selector(groupBy(_:)), Grouping.type.rawValue)]
    return menu
  }

  @objc private func sortBy(_ sender: NSMenuItem) { order = Order(rawValue: sender.tag) ?? order }

  @objc private func groupBy(_ sender: NSMenuItem) { grouping = Grouping(rawValue: sender.tag) ?? grouping }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(sortBy(_:)): menuItem.state = menuItem.tag == order.rawValue ? .on : .off
    case #selector(groupBy(_:)): menuItem.state = menuItem.tag == grouping.rawValue ? .on : .off
    case #selector(moveFilesToTrash(_:)): return target(menuItem) != nil
    case #selector(undo(_:)):
      menuItem.title = undoStack.undoMenuItemTitle
      return undoStack.canUndo
    case #selector(redo(_:)):
      menuItem.title = undoStack.redoMenuItemTitle
      return undoStack.canRedo
    default: break
    }

    return true
  }

  @objc func undo(_ sender: Any?) { undoStack.undo() }

  @objc func redo(_ sender: Any?) { undoStack.redo() }

  /// The context menu's memory, else the selected one.
  private func target(_ sender: Any?) -> URL? {
    if let url = (sender as? NSMenuItem)?.representedObject as? URL { return url }

    guard outline.selectedRow >= 0 else { return nil }

    return (outline.item(atRow: outline.selectedRow) as? MemoryRow)?.memory.url
  }

  /// Moves the memory to the Trash and drops its line from the MEMORY.md index; undo puts both back.
  @objc func moveFilesToTrash(_ sender: Any?) {
    guard let url = target(sender) else { return }

    trashMemory(at: url, index: folder.appending(path: "MEMORY.md"))
  }

  private func trashMemory(at url: URL, index: URL) {
    let removal: MemoryIndexRemoval?

    do {
      removal = try MemoryIndexRemoval(removing: url.lastPathComponent, from: String(contentsOf: index, encoding: .utf8))
    } catch CocoaError.fileReadNoSuchFile {
      removal = nil
    } catch {
      _ = presentError(error)
      return
    }

    var trashed: NSURL?

    do {
      try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
    } catch {
      _ = presentError(error)
      return
    }

    FileOperations.didRemove([url])

    var removedEntries: MemoryIndexRemoval?

    if let removal, !removal.isEmpty, write(removal.text, to: index) { removedEntries = removal }

    guard let trashed = trashed as URL? else { return }

    undoStack.registerUndo(withTarget: self) { sidebar in
      do {
        try FileManager.default.moveItem(at: trashed, to: url)
      } catch {
        _ = sidebar.presentError(error)
        return
      }

      sidebar.undoStack.registerUndo(withTarget: sidebar) { $0.trashMemory(at: url, index: index) }

      guard let removedEntries else { return }

      do {
        let current: String

        do {
          current = try String(contentsOf: index, encoding: .utf8)
        } catch CocoaError.fileReadNoSuchFile {
          current = ""
        }

        _ = sidebar.write(removedEntries.restoring(in: current), to: index)
      } catch {
        _ = sidebar.presentError(error)
      }
    }
    undoStack.setActionName(String(localized: .filesMoveToTrash))
  }

  private func write(_ text: String, to url: URL) -> Bool {
    do {
      try text.write(to: url, atomically: true, encoding: .utf8)
      return true
    } catch {
      _ = presentError(error)
      return false
    }
  }

  private func show(_ memories: [Memory]) {
    empty.isHidden = !memories.isEmpty

    guard memories != all else { return }

    all = memories
    relist()
  }

  /// Rebuilds the rows from every memory for the filter text, order and grouping, keeping the selection.
  private func relist() {
    guard isViewLoaded else { return }

    var listed = query.isEmpty ? all : all.filter { $0.name.localizedStandardContains(query) || $0.summary.localizedStandardContains(query) }

    if order == .modified { listed.sort { $0.modified > $1.modified } }

    let fresh = listed.map { memory in
      let row = memoryRows[memory.url] ?? MemoryRow(memory)
      row.memory = memory
      return row
    }
    memoryRows = Dictionary(fresh.map { ($0.memory.url, $0) }, uniquingKeysWith: { first, _ in first })
    let selected = outline.selectedRow < 0 ? nil : outline.item(atRow: outline.selectedRow) as? MemoryRow
    nested = [:]

    if grouping == .type {
      rows = []

      for type in Memory.types + [""] {
        let members = fresh.filter { type.isEmpty ? !Memory.types.contains($0.memory.type) : $0.memory.type == type }

        guard let title = members.first?.memory.typeTitle else { continue }

        let header = headers[title] ?? SidebarHeader(title)
        headers[title] = header
        nested[ObjectIdentifier(header)] = members
        rows.append(header)
      }
    } else {
      rows = fresh
    }

    isReloading = true
    outline.reloadData()

    for case let header as SidebarHeader in rows where !collapsed.contains(header.title) { outline.expandItem(header) }

    isReloading = false

    guard let selected, outline.row(forItem: selected) >= 0 else { return }

    outline.selectRowIndexes([outline.row(forItem: selected)], byExtendingSelection: false)
  }

  @objc private func clickRow(_ sender: Any?) {
    guard outline.clickedRow >= 0, let row = outline.item(atRow: outline.clickedRow) as? MemoryRow else { return }

    onSelect(row.memory.url)
  }

  /// Redraws the visible rows, so their links follow conversations as they come and go.
  func refreshCells() {
    guard isViewLoaded else { return }

    let visible = outline.rows(in: outline.visibleRect)
    outline.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)), columnIndexes: [0])
  }

  private func originSession(_ memory: Memory) -> Session? { memory.origin.flatMap(session) }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    guard outline.clickedRow >= 0, let row = outline.item(atRow: outline.clickedRow) as? MemoryRow else { return }

    if let origin = originSession(row.memory) {
      let item = menu.addItem(withTitle: String(localized: .memoriesOpenConversation), action: #selector(openConversation(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = origin
      menu.addItem(.separator())
    }

    let trash = menu.addItem(withTitle: String(localized: .filesMoveToTrash), action: #selector(moveFilesToTrash(_:)), keyEquivalent: "")
    trash.target = self
    trash.representedObject = row.memory.url
  }

  @objc private func openConversation(_ sender: NSMenuItem) {
    guard let origin = sender.representedObject as? Session else { return }

    onOpenSession(origin)
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let item else { return rows.count }

    return nested[ObjectIdentifier(item as AnyObject)]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let item else { return rows[index] }

    return (nested[ObjectIdentifier(item as AnyObject)] ?? [])[index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

  func outlineView(_ outlineView: NSOutlineView, selectionIndexesForProposedSelection indexes: IndexSet) -> IndexSet {
    IndexSet(indexes.filter { outlineView.item(atRow: $0) is MemoryRow })
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    guard item is MemoryRow else { return 26 }

    return outlineView.rowHeight + 12
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let header = item as? SidebarHeader {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = header.title
      return cell
    }

    guard let row = item as? MemoryRow else { return nil }

    let cell = outlineView.makeView(withIdentifier: MemoryCell.identifier, owner: nil) as? MemoryCell ?? MemoryCell()
    let origin = originSession(row.memory)
    cell.show(row.memory, origin: origin?.rowTitle)
    cell.onOrigin = { [unowned self] in origin.map(onOpenSession) }
    return cell
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isReloading, let header = notification.userInfo?["NSObject"] as? SidebarHeader else { return }

    collapsed.remove(header.title)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isReloading, let header = notification.userInfo?["NSObject"] as? SidebarHeader else { return }

    collapsed.insert(header.title)
  }
}

/// A memory's row: a symbol for its type, its name, its description on a second line, and a button to the conversation that wrote it.
private final class MemoryCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("MemoryCell")
  var onOrigin: () -> Void = {}
  private let symbol = NSImageView()
  private let originButton = NSButton(image: NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: String(localized: .memoriesOpenConversation)) ?? NSImage(), target: nil, action: nil)
  private let name = NSTextField(labelWithString: "")
  private let summary = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    summary.textColor = .secondaryLabelColor
    symbol.contentTintColor = .secondaryLabelColor
    symbol.setContentHuggingPriority(.required, for: .horizontal)

    for label in [name, summary] {
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    let text = NSStackView(views: [name, summary])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 1
    originButton.isBordered = false
    originButton.target = self
    originButton.action = #selector(openOrigin(_:))
    originButton.setContentHuggingPriority(.required, for: .horizontal)
    originButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    let row = NSStackView(views: [symbol, text, spacer, originButton])
    row.alignment = .centerY
    row.spacing = 6
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      row.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("MemoryCell is built in code") }

  @objc private func openOrigin(_ sender: Any?) { onOrigin() }

  /// `origin` is the title of the conversation that wrote the memory, nil when it is gone.
  func show(_ memory: Memory, origin: String?) {
    originButton.isHidden = origin == nil
    originButton.toolTip = origin
    symbol.image = NSImage(systemSymbolName: memory.symbol, accessibilityDescription: memory.type)
    name.stringValue = memory.name
    summary.stringValue = memory.summary
    summary.isHidden = memory.summary.isEmpty
    toolTip = memory.summary.isEmpty ? memory.url.path : memory.summary
  }
}
