import AppKit

/// The Viewer's items as rows that fill the panel, each with its full address or path. A click on a row shows it in Gallery; the
/// arrow keys only move the selection.
final class ViewerList: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
  var onPresent: (String) -> Void = { _ in }
  var onSelect: (String) -> Void = { _ in }
  var menuForItem: (String) -> NSMenu? = { _ in nil }
  let table = ViewerTableView()
  private let scroll = NSScrollView()
  private var items: [ViewerItem] = []
  private var selectedId: String?
  private var version = -1
  private var isReloading = false
  private weak var thumbnails: ViewerThumbnails?

  init() {
    super.init(frame: .zero)

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))

    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.rowHeight = 46
    table.style = .inset
    table.backgroundColor = .clear
    table.allowsEmptySelection = true
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(clicked)
    table.onOpen = { [unowned self] in selectedId.map(onPresent) }
    table.menu = NSMenu()
    table.menu?.delegate = self
    table.setAccessibilityLabel(String(localized: .viewerItems))
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.frame = bounds
    scroll.autoresizingMask = [.width, .height]
    addSubview(scroll)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerList is built in code") }

  func show(_ items: [ViewerItem], selected: String?, thumbnails: ViewerThumbnails) {
    self.thumbnails = thumbnails
    guard items != self.items || selected != selectedId || thumbnails.version != version else { return }

    self.items = items
    selectedId = selected
    version = thumbnails.version
    isReloading = true
    table.reloadData()
    table.selectRowIndexes(IndexSet(items.firstIndex { $0.id == selected }.map { [$0] } ?? []), byExtendingSelection: false)
    isReloading = false
  }

  func numberOfRows(in tableView: NSTableView) -> Int { items.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let cell = tableView.makeView(withIdentifier: ListCell.identifier, owner: nil) as? ListCell ?? ListCell()
    let item = items[row]

    cell.show(item, image: thumbnails?.image(for: item))
    return cell
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading, items.indices.contains(table.selectedRow) else { return }

    selectedId = items[table.selectedRow].id
    onSelect(items[table.selectedRow].id)
  }

  @objc private func clicked() {
    if items.indices.contains(table.clickedRow) { onPresent(items[table.clickedRow].id) }
  }

  /// The table draws the ring on the row under a right click and leaves the selection alone.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    guard items.indices.contains(table.clickedRow), let source = menuForItem(items[table.clickedRow].id) else { return }

    for item in source.items {
      source.removeItem(item)
      menu.addItem(item)
    }
  }
}

/// Return and Space open the selected row.
final class ViewerTableView: NSTableView {
  var onOpen: () -> Void = {}

  override func keyDown(with event: NSEvent) {
    if [36, 76, 49].contains(event.keyCode) { return onOpen() }

    super.keyDown(with: event)
  }
}

/// A row: the item's picture, its title, and its full address or path.
final class ListCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("ListCell")
  private let picture = ViewerThumbnailView()
  private let title = NSTextField(labelWithString: "")
  private let address = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    title.lineBreakMode = .byTruncatingTail
    address.font = .systemFont(ofSize: 11)
    address.textColor = .secondaryLabelColor
    address.lineBreakMode = .byTruncatingMiddle
    textField = title

    for view in [picture, title, address] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    for label in [title, address] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }

    NSLayoutConstraint.activate([
      picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      picture.centerYAnchor.constraint(equalTo: centerYAnchor),
      picture.widthAnchor.constraint(equalToConstant: 48),
      picture.heightAnchor.constraint(equalToConstant: 36),
      title.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 10),
      title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      title.topAnchor.constraint(equalTo: topAnchor, constant: 6),
      address.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      address.trailingAnchor.constraint(equalTo: title.trailingAnchor),
      address.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ListCell is built in code") }

  func show(_ item: ViewerItem, image: NSImage?) {
    picture.kind = item.kind
    picture.image = image
    title.stringValue = item.label
    address.stringValue = item.address
    toolTip = item.address
  }
}
