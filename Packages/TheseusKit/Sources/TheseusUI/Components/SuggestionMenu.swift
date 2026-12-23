import AppKit

/// Suggestions for text being typed, in a panel by that text that looks and acts like a menu: a row per suggestion, its title over a
/// dimmed subtitle, the highlighted one in the accent color. The text keeps the keyboard, so its owner passes the arrow keys to
/// `moveHighlight(by:)` and picks `highlighted` on Return. The pointer highlights the row under it and a click picks. A click anywhere
/// else, or the window losing the keyboard, closes the menu.
@MainActor
package final class SuggestionMenu: NSObject, NSTableViewDataSource, NSTableViewDelegate {
  package struct Item: Equatable {
    package var title: String
    package var subtitle: String

    package init(title: String, subtitle: String) {
      self.title = title
      self.subtitle = subtitle
    }
  }

  /// A click on a row.
  package var onPick: (Int) -> Void = { _ in }
  /// The menu closed itself, after a click outside it or its window losing the keyboard.
  package var onClose: () -> Void = {}
  package var isShown: Bool { panel.parent != nil }
  package var highlighted: Int { table.selectedRow }

  private static let width = 360.0
  private static let maxHeight = 320.0
  private static let cornerRadius = 13.0
  /// Between the menu and the text it hangs by.
  private static let gap = 4.0
  /// From the menu's edge to a row's title, so the titles line up with the text they complete.
  private static let titleInset = 16.0
  private static let rowHeights = (plain: 24.0, subtitled: 38.0)

  private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
  private let table = NSTableView()
  private var items: [Item] = []
  private var pointer: PointerSelection?
  private var clickMonitor: Any?

  /// `label` names the list to VoiceOver.
  package init(label: String) {
    super.init()
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("suggestion"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .inset
    table.backgroundColor = .clear
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.refusesFirstResponder = true
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(clickRow(_:))
    table.setAccessibilityLabel(label)
    pointer = PointerSelection(table) { [unowned self] row in table.selectRowIndexes([row], byExtendingSelection: false) }

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.translatesAutoresizingMaskIntoConstraints = false

    let glass = NSGlassEffectView()
    glass.cornerRadius = Self.cornerRadius
    glass.contentView = scroll
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: glass.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: glass.trailingAnchor)
    ])

    panel.contentView = glass
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.animationBehavior = .none
  }

  /// Shows `items` above `anchor`, the first character of the text they complete in screen coordinates, or below it where the screen
  /// has no room above. New items highlight the first; the same items keep the highlight.
  package func show(_ items: [Item], at anchor: NSRect, in window: NSWindow) {
    guard !items.isEmpty else { return close() }

    let changed = items != self.items

    if changed {
      self.items = items
      table.reloadData()
    }

    // The inset style leaves room above the first row, and the menu leaves as much below the last.
    let rows = table.rect(ofRow: 0).minY + table.rect(ofRow: items.count - 1).maxY
    let size = NSSize(width: Self.width, height: min(rows, Self.maxHeight))
    var origin = NSPoint(x: anchor.minX - Self.titleInset, y: anchor.maxY + Self.gap)

    if let visible = window.screen?.visibleFrame {
      if origin.y + size.height > visible.maxY { origin.y = anchor.minY - Self.gap - size.height }

      origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
    }

    panel.setFrame(NSRect(origin: origin, size: size), display: true)

    if panel.parent == nil {
      window.addChildWindow(panel, ordered: .above)
      NotificationCenter.default.addObserver(self, selector: #selector(closeItself), name: NSWindow.didResignKeyNotification, object: window)
      clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
        // Local monitors run on the main thread.
        nonisolated(unsafe) let incoming = event
        MainActor.assumeIsolated {
          guard let self, incoming.window !== self.panel else { return }

          self.closeItself()
        }
        return event
      }
    }

    guard changed else { return }

    table.selectRowIndexes([0], byExtendingSelection: false)
    table.scrollRowToVisible(0)
  }

  package func close() {
    guard let window = panel.parent else { return }

    window.removeChildWindow(panel)
    panel.orderOut(nil)
    items = []
    NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)

    if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }

    clickMonitor = nil
  }

  @objc private func closeItself() {
    close()
    onClose()
  }

  /// Moves the highlight `step` rows, stopping at the first and last.
  package func moveHighlight(by step: Int) {
    let row = min(max(table.selectedRow + step, 0), items.count - 1)
    table.selectRowIndexes([row], byExtendingSelection: false)
    table.scrollRowToVisible(row)
  }

  @objc private func clickRow(_ sender: Any?) {
    guard table.clickedRow >= 0 else { return }

    onPick(table.clickedRow)
  }

  package func numberOfRows(in tableView: NSTableView) -> Int { items.count }

  package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { items[row].subtitle.isEmpty ? Self.rowHeights.plain : Self.rowHeights.subtitled }

  package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MenuRowView() }

  /// A click under the last row proposes no selection, which would leave Return with no row to pick.
  package func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet { proposed.isEmpty ? tableView.selectedRowIndexes : proposed }

  package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let cell = tableView.makeView(withIdentifier: SuggestionCell.identifier, owner: nil) as? SuggestionCell ?? SuggestionCell()
    cell.show(items[row])
    return cell
  }

  /// The keyboard is in the text, so VoiceOver hears of the highlighted row from an announcement.
  package func tableViewSelectionDidChange(_ notification: Notification) {
    guard let window = panel.parent, items.indices.contains(table.selectedRow) else { return }

    let item = items[table.selectedRow]
    let spoken = item.subtitle.isEmpty ? item.title : "\(item.title), \(item.subtitle)"
    NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }
}

/// A suggestion's row: its title, and its subtitle below when it has one.
private final class SuggestionCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("SuggestionCell")
  private let title = NSTextField(labelWithString: "")
  private let subtitle = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    textField = title
    title.font = .menuFont(ofSize: 0)
    subtitle.font = .menuFont(ofSize: NSFont.smallSystemFontSize)
    subtitle.textColor = .secondaryLabelColor

    for label in [title, subtitle] {
      label.lineBreakMode = .byTruncatingTail
      label.allowsExpansionToolTips = true
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    let lines = NSStackView(views: [title, subtitle])
    lines.orientation = .vertical
    lines.alignment = .leading
    lines.spacing = 1
    lines.translatesAutoresizingMaskIntoConstraints = false
    addSubview(lines)
    NSLayoutConstraint.activate([
      lines.leadingAnchor.constraint(equalTo: leadingAnchor),
      lines.trailingAnchor.constraint(equalTo: trailingAnchor),
      lines.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SuggestionCell is built in code") }

  func show(_ item: SuggestionMenu.Item) {
    title.stringValue = item.title
    subtitle.stringValue = item.subtitle
    subtitle.isHidden = item.subtitle.isEmpty
  }
}
