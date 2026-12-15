import AppKit

/// The Organizer's sidebar: one row per section, its symbol, title, and the kind's row count or Doctor's failing checks.
final class OrganizerSourceList: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  private let table = NSTableView()
  private let sections = OrganizerSection.allCases
  private var counts: [OrganizerSection: Int] = [:]
  /// Runs after the user picks another section.
  var onSelect: (OrganizerSection) -> Void = { _ in }

  var selected: OrganizerSection { sections[max(table.selectedRow, 0)] }

  override func loadView() {
    let scroll = NSScrollView()
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("section"))

    table.addTableColumn(column)
    table.headerView = nil
    table.style = .sourceList
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .organizerSections))
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    view = scroll
    table.selectRowIndexes([0], byExtendingSelection: false)
  }

  func show(counts: [OrganizerSection: Int]) {
    let row = table.selectedRow

    self.counts = counts
    table.reloadData()
    table.selectRowIndexes([max(row, 0)], byExtendingSelection: false)
  }

  func select(_ section: OrganizerSection) {
    guard let row = sections.firstIndex(of: section) else { return }

    table.selectRowIndexes([row], byExtendingSelection: false)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { sections.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let identifier = NSUserInterfaceItemIdentifier("section")
    let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? OrganizerSourceCell ?? OrganizerSourceCell()
    let section = sections[row]

    cell.identifier = identifier
    cell.imageView?.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil)
    cell.textField?.stringValue = section.title
    cell.count.stringValue = counts[section].map { $0.formatted() } ?? ""
    return cell
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { sections[row].title }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard table.selectedRow >= 0 else { return }

    onSelect(selected)
  }

  /// The source list always has a section, so a click below the last row keeps the one shown.
  func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
    proposedSelectionIndexes.isEmpty ? tableView.selectedRowIndexes : proposedSelectionIndexes
  }
}

private final class OrganizerSourceCell: NSTableCellView {
  let count = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)

    let symbol = NSImageView()
    let title = NSTextField(labelWithString: "")

    title.lineBreakMode = .byTruncatingTail
    count.textColor = .secondaryLabelColor
    count.alignment = .right
    count.setContentCompressionResistancePriority(.required, for: .horizontal)
    imageView = symbol
    textField = title

    for view in [symbol, title, count] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      symbol.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      symbol.centerYAnchor.constraint(equalTo: centerYAnchor),
      symbol.widthAnchor.constraint(equalToConstant: 18),
      title.leadingAnchor.constraint(equalTo: symbol.trailingAnchor, constant: 6),
      title.centerYAnchor.constraint(equalTo: centerYAnchor),
      count.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 6),
      count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      count.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("OrganizerSourceCell is built in code") }
}
