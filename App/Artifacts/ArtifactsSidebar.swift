import AppKit

/// The Artifacts window's source list: a search field over Pinned, Artifacts and Shared with You, or a failed fetch's reason with Retry.
final class ArtifactsSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
  private final class SectionNode: NSObject {
    let section: ArtifactSection
    let children: [RowNode]

    init(_ section: ArtifactSection) {
      self.section = section
      children = section.rows.map(RowNode.init)
    }
  }

  private final class RowNode: NSObject {
    let row: ArtifactRow
    init(_ row: ArtifactRow) { self.row = row }
  }

  /// Runs after the user picks another row.
  var onSelect: (ArtifactRow) -> Void = { _ in }
  var onRetry: () -> Void = {}
  /// The picked artifact's id, kept while a search hides its row.
  var selectedId: String?
  var selectedRow: ArtifactRow? { rows.first { $0.id == selectedId } }
  private var rows: [ArtifactRow] = []
  private var sections: [SectionNode] = []
  private var isReloading = false
  private let outline = NSOutlineView()
  private let search = NSSearchField()
  private let scroll = NSScrollView()
  private let failure = NSStackView()
  private let headline = NSTextField(labelWithString: "")
  private let detail = NSTextField(wrappingLabelWithString: "")

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
    let menu = NSMenu()
    let retry = NSButton(title: String(localized: .artifactsRetry), target: self, action: #selector(retry(_:)))
    let root = NSView()

    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.style = .sourceList
    outline.floatsGroupRows = false
    outline.dataSource = self
    outline.delegate = self
    outline.setAccessibilityLabel(String(localized: .artifactsTitle))
    menu.delegate = self
    outline.menu = menu
    scroll.documentView = outline
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true

    search.placeholderString = String(localized: .artifactsSearchPlaceholder)
    search.delegate = self
    search.sendsSearchStringImmediately = true
    search.target = self
    search.action = #selector(filter(_:))

    headline.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    headline.alignment = .center
    headline.isSelectable = true
    detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    detail.textColor = .secondaryLabelColor
    detail.alignment = .center
    detail.isSelectable = true
    failure.setViews([headline, detail, retry], in: .center)
    failure.orientation = .vertical
    failure.spacing = 8
    failure.isHidden = true

    for view in [search, scroll, failure] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      search.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
      search.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
      search.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
      scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
      scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      failure.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      failure.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      failure.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = root
  }

  /// The list takes the keyboard when the window opens, so the arrow keys work at once.
  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(outline)
  }

  func show(_ newRows: [ArtifactRow]) {
    rows = newRows
    failure.isHidden = true
    scroll.isHidden = false
    search.isEnabled = true
    rebuild()
  }

  /// A failed fetch takes the list's place, so it never reads as an account with no artifacts.
  func show(_ failed: ArtifactsFailure) {
    headline.stringValue = failed.headline
    detail.stringValue = failed.detail
    detail.isHidden = failed.detail.isEmpty
    failure.isHidden = false
    scroll.isHidden = true
    search.isEnabled = false
  }

  /// Rebuilds the groups for the search and selects the picked row again when it is still listed.
  private func rebuild() {
    isReloading = true
    defer { isReloading = false }

    sections = artifactSections(rows, matching: search.stringValue).map(SectionNode.init)
    outline.reloadData()
    outline.expandItem(nil, expandChildren: true)

    let index = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? RowNode)?.row.id == selectedId }

    guard let index else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([index], byExtendingSelection: false)
    outline.scrollRowToVisible(index)
  }

  @objc private func filter(_ sender: NSSearchField) { rebuild() }

  @objc private func retry(_ sender: Any?) { onRetry() }

  /// Up and Down move the list's selection while the search field keeps the keyboard.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    let step = [#selector(NSResponder.moveUp(_:)): -1, #selector(NSResponder.moveDown(_:)): 1][commandSelector]

    guard let step else { return false }

    var index = outline.selectedRow

    repeat { index += step } while outline.item(atRow: index) is SectionNode

    if (0..<outline.numberOfRows).contains(index) {
      outline.selectRowIndexes([index], byExtendingSelection: false)
      outline.scrollRowToVisible(index)
    }

    return true
  }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? SectionNode)?.children.count ?? (item == nil ? sections.count : 0) }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? SectionNode)?.children[index] ?? sections[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is SectionNode }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SectionNode }

  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is RowNode }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { item is RowNode ? 40 : 26 }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? RowNode)?.row.title }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    if let section = item as? SectionNode {
      let identifier = NSUserInterfaceItemIdentifier("group")
      let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView ?? groupCell(identifier)

      cell.textField?.stringValue = section.section.group.title
      return cell
    }

    guard let row = (item as? RowNode)?.row else { return nil }

    let identifier = NSUserInterfaceItemIdentifier("artifact")
    let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? ArtifactCell ?? ArtifactCell(identifier)

    cell.show(row)
    return cell
  }

  private func groupCell(_ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
    let cell = NSTableCellView()
    let label = NSTextField(labelWithString: "")

    cell.identifier = identifier
    label.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(label)
    cell.textField = label
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
      label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
    ])
    return cell
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading, let row = (outline.item(atRow: outline.selectedRow) as? RowNode)?.row else { return }

    selectedId = row.id
    onSelect(row)
  }

  // MARK: Context menu

  /// Acts on the clicked row without changing the selection; the window's commands read the address from the item.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    guard let row = (outline.item(atRow: outline.clickedRow) as? RowNode)?.row else { return }

    for (title, action) in [(LocalizedStringResource.viewerItemCopyAddress, #selector(ArtifactsWindowController.copyItemAddress(_:))), (.viewerItemOpenInBrowser, #selector(ArtifactsWindowController.openItemInBrowser(_:)))] {
      menu.addItem(withTitle: String(localized: title), action: action, keyEquivalent: "").representedObject = row.openURL
    }
  }
}

/// A row: the title over the type and the age.
private final class ArtifactCell: NSTableCellView {
  private let subtitle = NSTextField(labelWithString: "")

  init(_ identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier

    let title = NSTextField(labelWithString: "")
    let column = NSStackView(views: [title, subtitle])

    title.lineBreakMode = .byTruncatingTail
    subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    subtitle.textColor = .secondaryLabelColor
    subtitle.lineBreakMode = .byTruncatingTail
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 1
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    textField = title
    NSLayoutConstraint.activate([
      column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      column.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      column.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactCell is built in code") }

  func show(_ row: ArtifactRow) {
    textField?.stringValue = row.title
    subtitle.stringValue = [row.typeTitle, row.updatedAt.formatted(.relative(presentation: .named))].compactMap(\.self).joined(separator: " · ")
  }
}
