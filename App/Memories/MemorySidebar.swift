import AppKit
import TheseusCore
import TheseusUI

/// A memory's sidebar row. One object per file, so the outline sees the same item across reloads.
private final class MemoryRow {
  var memory: Memory

  init(_ memory: Memory) { self.memory = memory }
}

/// A project window's memories list: each file of the project's Claude memory, reloaded when the folder changes. A click shows the file.
final class MemorySidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
  var onSelect: (URL) -> Void = { _ in }
  let outline = NSOutlineView()
  private let folder: URL
  private let projects: URL
  private let empty = NSTextField(labelWithString: String(localized: .memoriesEmpty))
  private var rows: [MemoryRow] = []
  private var watch: Task<Void, Never>?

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

    watch = Task { [weak self, folder, projects] in
      for await _ in treeChanges(in: projects, matching: folder) {
        let memories = await Task.detached { Memory.all(in: folder) }.value
        self?.show(memories)
      }
    }
  }

  private func show(_ memories: [Memory]) {
    empty.isHidden = !memories.isEmpty

    guard memories != rows.map(\.memory) else { return }

    let selected = outline.selectedRow < 0 ? nil : (outline.item(atRow: outline.selectedRow) as? MemoryRow)?.memory.url
    let byURL = Dictionary(rows.map { ($0.memory.url, $0) }, uniquingKeysWith: { first, _ in first })
    rows = memories.map { memory in
      let row = byURL[memory.url] ?? MemoryRow(memory)
      row.memory = memory
      return row
    }
    outline.reloadData()

    guard let index = rows.firstIndex(where: { $0.memory.url == selected }) else { return }

    outline.selectRowIndexes([index], byExtendingSelection: false)
  }

  @objc private func clickRow(_ sender: Any?) {
    guard outline.clickedRow >= 0, let row = outline.item(atRow: outline.clickedRow) as? MemoryRow else { return }

    onSelect(row.memory.url)
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? rows.count : 0 }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { rows[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { sidebarMetrics(outlineView.effectiveRowSizeStyle).rowHeight + 12 }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let row = item as? MemoryRow else { return nil }

    let cell = outlineView.makeView(withIdentifier: MemoryCell.identifier, owner: nil) as? MemoryCell ?? MemoryCell()
    cell.show(row.memory)
    return cell
  }
}

/// A memory's row: a symbol for its type, its name, and its description on a second line.
private final class MemoryCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("MemoryCell")
  private let symbol = NSImageView()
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
    let row = NSStackView(views: [symbol, text])
    row.alignment = .centerY
    row.spacing = 6
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
      row.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("MemoryCell is built in code") }

  func show(_ memory: Memory) {
    symbol.image = NSImage(systemSymbolName: memory.symbol, accessibilityDescription: memory.type)
    name.stringValue = memory.name
    summary.stringValue = memory.summary
    summary.isHidden = memory.summary.isEmpty
    toolTip = memory.summary.isEmpty ? memory.url.path : memory.summary
  }
}
