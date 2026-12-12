import AppKit
import ClaudeEngine
import TheseusCore

/// The Settings tab listing the favorites: drag to reorder, Delete to remove. Changes save as they are made.
@MainActor
final class FavoritesPane: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  private static let rowType = NSPasteboard.PasteboardType("net.johnsolo.Theseus.favorite-row")
  private let table = FavoritesTable()
  private let remove = NSButton(image: NSImage(named: NSImage.removeTemplateName)!, target: nil, action: nil)
  private var store: FavoriteStore { .shared }

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("favorite"))
    column.title = String(localized: .favoritesEditorFavorite)
    table.addTableColumn(column)
    table.dataSource = self
    table.delegate = self
    table.style = .fullWidth
    table.usesAlternatingRowBackgroundColors = true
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
    remove.toolTip = String(localized: .favoritesEditorRemove)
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
      scroll.heightAnchor.constraint(equalToConstant: 200),
      remove.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -1),
      remove.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
      remove.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
    ])
    view = content
    preferredContentSize = content.fittingSize

    // A favorite saved from a conversation while Settings is open shows here at once.
    keepCurrent(table) { [weak self] table in
      guard let self else { return }

      _ = store.favorites
      table.reloadData()
      remove.isEnabled = !table.selectedRowIndexes.isEmpty
    }
  }

  @objc private func removeSelected(_ sender: Any?) {
    let rows = table.selectedRowIndexes
    guard !rows.isEmpty else { return }

    store.favorites = store.favorites.enumerated().filter { !rows.contains($0.offset) }.map(\.element)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { store.favorites.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    // Settings has no conversation, so the names come from the models the CLI last reported.
    let field = NSTextField(labelWithString: store.favorites[row].title(among: InitializeInfo.Model.lastReported))
    let cell = NSTableCellView()
    field.lineBreakMode = .byTruncatingTail
    field.translatesAutoresizingMaskIntoConstraints = false
    cell.textField = field
    cell.addSubview(field)
    NSLayoutConstraint.activate([
      field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
      field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
      field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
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
    guard let from = info.draggingPasteboard.string(forType: Self.rowType).flatMap(Int.init) else { return false }

    var favorites = store.favorites
    let favorite = favorites.remove(at: from)
    favorites.insert(favorite, at: from < row ? row - 1 : row)
    store.favorites = favorites
    return true
  }
}

/// Delete and Forward Delete remove the selected rows.
private final class FavoritesTable: NSTableView {
  var onDelete: () -> Void = {}

  override func keyDown(with event: NSEvent) {
    let deletes = [Character(UnicodeScalar(NSDeleteCharacter)!), Character(UnicodeScalar(NSDeleteFunctionKey)!)]
    guard let key = event.charactersIgnoringModifiers?.first, deletes.contains(key) else { return super.keyDown(with: event) }

    onDelete()
  }
}
