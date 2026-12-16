import AppKit
import TheseusCore

/// An artifact's sidebar row; the outline takes objects as items.
private final class ArtifactRow {
  let artifact: LocalArtifact

  init(_ artifact: LocalArtifact) { self.artifact = artifact }
}

/// A project window's artifacts list: the folders in the project with an `artifact.webmanifest`, narrowed by the filter text. Picking a row shows the artifact in the Viewer.
final class ArtifactsSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
  var onSelect: (LocalArtifact) -> Void = { _ in }
  /// Text from the filter field; only artifacts whose name or folder contains it list.
  var query = "" {
    didSet { if query != oldValue { relist() } }
  }
  let outline = NSOutlineView()
  private let discovery: ProjectFiles
  private var project: URL { discovery.project }
  private let empty = NSTextField(labelWithString: String(localized: .artifactsEmpty))
  /// Nil until the first search finishes.
  private var all: [LocalArtifact]?
  private var rows: [ArtifactRow] = []
  /// The folder to select once the search finds it.
  private var pending: String?
  private var isReloading = false

  init(discovery: ProjectFiles) {
    self.discovery = discovery
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ArtifactsSidebar is built in code") }

  override func loadView() {
    outline.configureSidebar(column: "artifact", for: self, label: String(localized: .sidebarArtifacts))
    outline.backgroundColor = .clear
    outline.rowSizeStyle = .default
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center
    empty.isHidden = all?.isEmpty != true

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

  func activate(_ activation: SidebarActivation) {
    keepCurrent(activation) { [weak self] _ in
      guard let self else { return }

      let found = discovery.artifacts
      guard all != found else { return }

      all = found
      relist()
    }
  }

  /// Selects the artifact in `folder`, now or once the search finds it.
  func select(_ folder: String) {
    pending = folder
    relist()
  }

  private func relist() {
    guard isViewLoaded else { return }

    let selected = pending ?? (outline.item(atRow: outline.selectedRow) as? ArtifactRow)?.artifact.folder.path

    empty.isHidden = all?.isEmpty != true
    rows = artifacts(all ?? [], matching: query).map(ArtifactRow.init)
    isReloading = true
    outline.reloadData()

    if let index = rows.firstIndex(where: { $0.artifact.folder.path == selected }) {
      outline.selectRowIndexes([index], byExtendingSelection: false)
      outline.scrollRowToVisible(index)

      pending = nil
    }

    isReloading = false
  }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? rows.count : 0 }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { rows[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { outlineView.rowHeight + 12 }

  func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? ArtifactRow)?.artifact.manifest.name }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let artifact = (item as? ArtifactRow)?.artifact else { return nil }

    let identifier = NSUserInterfaceItemIdentifier("artifact")
    let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? ArtifactCell ?? ArtifactCell(identifier)

    cell.show(artifact, in: project)
    return cell
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading, let artifact = (outline.item(atRow: outline.selectedRow) as? ArtifactRow)?.artifact else { return }

    onSelect(artifact)
  }
}

/// A row: the name over the folder, relative to the project.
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
    subtitle.lineBreakMode = .byTruncatingMiddle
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

  func show(_ artifact: LocalArtifact, in project: URL) {
    let folder = artifact.folder.path
    let relative = folder.hasPrefix(project.path + "/") ? String(folder.dropFirst(project.path.count + 1)) : (folder as NSString).abbreviatingWithTildeInPath

    textField?.stringValue = artifact.manifest.name
    subtitle.stringValue = folder == project.path ? "." : relative
    toolTip = folder
  }
}
