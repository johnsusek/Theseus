import AppKit
import TheseusCore

/// The Settings tab listing the bookmarks: drag to reorder, Delete to remove. Changes save as they are made.
@MainActor
final class BookmarksPane: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  private static let rowType = NSPasteboard.PasteboardType("net.johnsolo.Theseus.bookmark-row")
  private static let nameColumn = NSUserInterfaceItemIdentifier("name")
  private let app: AppDelegate
  private let table = BookmarksTable()
  private let remove = NSButton(image: NSImage(named: NSImage.removeTemplateName)!, target: nil, action: nil)
  private var rows: [(link: ItemLink, path: String?)] = []

  init(app: AppDelegate) {
    self.app = app
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("BookmarksPane is built in code") }

  override func loadView() {
    for (identifier, title, width) in [(Self.nameColumn, LocalizedStringResource.bookmarksColumnName, 260.0), (NSUserInterfaceItemIdentifier("project"), .bookmarksColumnProject, 140)] {
      let column = NSTableColumn(identifier: identifier)
      column.title = String(localized: title)
      column.width = width
      table.addTableColumn(column)
    }

    table.autosaveName = "Bookmarks"
    table.autosaveTableColumns = true

    table.dataSource = self
    table.delegate = self
    table.style = .fullWidth
    table.usesAlternatingRowBackgroundColors = true
    table.allowsMultipleSelection = true
    table.registerForDraggedTypes([Self.rowType])
    table.onDelete = { [unowned self] in removeSelected(nil) }

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder

    remove.bezelStyle = .smallSquare
    remove.target = self
    remove.action = #selector(removeSelected(_:))
    remove.isEnabled = false
    remove.toolTip = String(localized: .bookmarkRemove)
    remove.setAccessibilityLabel(remove.toolTip)

    let content = NSView()

    for view in [scroll, remove] {
      view.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(view)
    }

    NSLayoutConstraint.activate([
      content.widthAnchor.constraint(equalToConstant: 460),
      scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
      scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
      scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
      scroll.heightAnchor.constraint(equalToConstant: 240),
      remove.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -1),
      remove.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
      remove.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
    ])
    view = content
    preferredContentSize = content.fittingSize
    keepCurrent(self) { $0.reload() }
  }

  /// Locating finds bookmarked files moved while the tab was hidden, which no observation reports.
  override func viewWillAppear() {
    super.viewWillAppear()
    reload()
  }

  private func reload() {
    rows = app.linkStore.locatedBookmarks()
    table.reloadData()
    remove.isEnabled = !table.selectedRowIndexes.isEmpty
  }

  @objc private func removeSelected(_ sender: Any?) {
    let links = table.selectedRowIndexes.map { rows[$0].link }
    guard !links.isEmpty else { return }

    do {
      try app.linkStore.toggleBookmark(links)
    } catch {
      showError(error, as: String(localized: .bookmarkFailed), on: view.window)
    }
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let (link, path) = rows[row]
    let cell = NSTableCellView()
    let field = NSTextField(labelWithString: link.project)
    field.lineBreakMode = .byTruncatingTail
    field.translatesAutoresizingMaskIntoConstraints = false
    cell.textField = field
    cell.addSubview(field)
    NSLayoutConstraint.activate([field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])

    guard tableColumn?.identifier == Self.nameColumn else {
      field.stringValue = URL(filePath: link.project).lastPathComponent
      field.toolTip = link.project
      field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
      return cell
    }

    let menuItem = BookmarksMenuDelegate.item(link, path: path, app: app)
    let icon = NSImageView(image: menuItem.image ?? NSImage())
    icon.translatesAutoresizingMaskIntoConstraints = false
    cell.imageView = icon
    cell.addSubview(icon)
    field.stringValue = menuItem.title
    field.toolTip = menuItem.toolTip
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
      icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),
      field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)
    ])
    return cell
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    remove.isEnabled = !table.selectedRowIndexes.isEmpty
  }

  func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
    let item = NSPasteboardItem()
    item.setString(String(row), forType: Self.rowType)
    return item
  }

  func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
    guard dropOperation == .above, info.draggingSource as? NSTableView === table else { return [] }

    return .move
  }

  func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
    var offsets = IndexSet()

    info.enumerateDraggingItems(options: [], for: tableView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
      if let offset = (item.item as? NSPasteboardItem)?.string(forType: Self.rowType).flatMap(Int.init) { offsets.insert(offset) }
    }

    guard !offsets.isEmpty else { return false }

    do {
      try app.linkStore.moveBookmarks(fromOffsets: offsets, toOffset: row)
    } catch {
      showError(error, as: String(localized: .bookmarkFailed), on: view.window)
    }

    return true
  }
}

/// Delete and Forward Delete remove the selected rows.
private final class BookmarksTable: NSTableView {
  var onDelete: () -> Void = {}

  override func keyDown(with event: NSEvent) {
    let deletes = [Character(UnicodeScalar(NSDeleteCharacter)!), Character(UnicodeScalar(NSDeleteFunctionKey)!)]
    guard let key = event.charactersIgnoringModifiers?.first, deletes.contains(key) else { return super.keyDown(with: event) }

    onDelete()
  }
}
