import AppKit
import TheseusCore

/// The Artifacts window's source list: a search field over the artifacts found in the projects, or a line saying there are none.
final class ArtifactsSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
  private final class RowNode: NSObject {
    let artifact: LocalArtifact
    init(_ artifact: LocalArtifact) { self.artifact = artifact }
  }

  /// Runs after the user picks another row.
  var onSelect: (LocalArtifact) -> Void = { _ in }
  /// The picked artifact's folder path, kept while a search hides its row.
  var selectedId: String?
  var selectedRow: LocalArtifact? { all.first { $0.folder.path == selectedId } }
  private var all: [LocalArtifact] = []
  private var rows: [RowNode] = []
  private var isReloading = false
  private let outline = NSOutlineView()
  private let search = NSSearchField()
  private let scroll = NSScrollView()
  private let empty = NSTextField(labelWithString: "")

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
    let menu = NSMenu()
    let root = NSView()

    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.style = .sourceList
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

    empty.stringValue = String(localized: .artifactsEmpty)
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    empty.isHidden = true

    for view in [search, scroll, empty] as [NSView] {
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
      empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = root
  }

  /// The list takes the keyboard when the window opens, so the arrow keys work at once.
  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(outline)
  }

  func show(_ found: [LocalArtifact]) {
    all = found
    empty.isHidden = !found.isEmpty
    scroll.isHidden = found.isEmpty
    search.isEnabled = !found.isEmpty
    rebuild()
  }

  func select(_ folder: String) {
    selectedId = folder

    if isViewLoaded { rebuild() }
  }

  /// Filters the rows by the search and selects the picked row again when it is still listed.
  private func rebuild() {
    isReloading = true
    defer { isReloading = false }

    rows = artifacts(all, matching: search.stringValue).map(RowNode.init)
    outline.reloadData()

    let index = rows.firstIndex { $0.artifact.folder.path == selectedId }

    guard let index else { return outline.deselectAll(nil) }

    outline.selectRowIndexes([index], byExtendingSelection: false)
    outline.scrollRowToVisible(index)
  }

  @objc private func filter(_ sender: NSSearchField) { rebuild() }

  /// Up and Down move the list's selection while the search field keeps the keyboard.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    let step = [#selector(NSResponder.moveUp(_:)): -1, #selector(NSResponder.moveDown(_:)): 1][commandSelector]

    guard let step else { return false }

    let index = outline.selectedRow + step

    if (0..<outline.numberOfRows).contains(index) {
      outline.selectRowIndexes([index], byExtendingSelection: false)
      outline.scrollRowToVisible(index)
    }

    return true
  }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? rows.count : 0 }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { rows[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { 40 }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? RowNode)?.artifact.manifest.name }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let artifact = (item as? RowNode)?.artifact else { return nil }

    let identifier = NSUserInterfaceItemIdentifier("artifact")
    let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? ArtifactCell ?? ArtifactCell(identifier)

    cell.show(artifact)
    return cell
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading, let artifact = (outline.item(atRow: outline.selectedRow) as? RowNode)?.artifact else { return }

    selectedId = artifact.folder.path
    onSelect(artifact)
  }

  // MARK: Context menu

  /// Acts on the clicked row without changing the selection; the window's commands read the artifact from the item.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()

    guard let artifact = (outline.item(atRow: outline.clickedRow) as? RowNode)?.artifact else { return }

    for (title, action) in [(LocalizedStringResource.viewerItemCopyAddress, #selector(ArtifactsWindowController.copyItemAddress(_:))), (.viewerItemOpenInBrowser, #selector(ArtifactsWindowController.openItemInBrowser(_:)))] {
      menu.addItem(withTitle: String(localized: title), action: action, keyEquivalent: "").representedObject = artifact
    }
  }
}

/// A row: the name over the folder.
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

  func show(_ artifact: LocalArtifact) {
    textField?.stringValue = artifact.manifest.name
    subtitle.stringValue = (artifact.folder.path as NSString).abbreviatingWithTildeInPath
  }
}
