import AppKit
import TheseusCore

/// A project window's toolbar search field and the quick picker under it: one line per result, at most ten, then Show All Results.
/// Up and Down move through the rows while the field keeps the keyboard, Return opens the selected one, Command-Return opens the
/// Search list and Esc closes the popover. While the sidebar shows the Search list, the field drives the list and no popover opens.
@MainActor
final class SearchPopover: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
  private enum Line {
    case header(String)
    case result(SearchGroup)
    case note(String)
    case loading
    case showAll
  }

  let item: NSSearchToolbarItem
  private unowned let host: ProjectWindowController
  private let run: SearchRun
  private let popover = NSPopover()
  private let table = NSTableView()
  private let scroll = NSScrollView()
  private var lines: [Line] = []
  /// The field sends its text again when it loses the keyboard, which must not bring back a popover a result just closed.
  private var lastTyped = ""
  /// The query whose results the table lists; new results select their first row and open the popover.
  private var listedTyped = ""
  /// The field's text when a pick closed the popover, whose results must not open it again when they come in late.
  private var pickedTyped: String?
  private static let width = 460.0
  private static let limit = 10

  init(identifier: NSToolbarItem.Identifier, host: ProjectWindowController) {
    item = NSSearchToolbarItem(itemIdentifier: identifier)
    self.host = host
    run = host.searchRun
    super.init()
    let title = String(localized: .toolbarSearch)
    item.label = title
    item.paletteLabel = title
    item.preferredWidthForSearchField = 220
    item.searchField.placeholderString = String(localized: .searchPlaceholder)
    item.searchField.sendsSearchStringImmediately = true
    item.searchField.delegate = self
    item.searchField.target = self
    item.searchField.action = #selector(queryChanged(_:))

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.headerView = nil
    table.style = .inset
    table.backgroundColor = .clear
    table.refusesFirstResponder = true
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(openClicked(_:))
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    scroll.frame = NSRect(x: 0, y: 0, width: Self.width, height: 100)

    let controller = NSViewController()
    controller.view = scroll
    popover.contentViewController = controller
    popover.behavior = .semitransient
    popover.animates = false

    keepCurrent(self) { search in search.show(search.run.found, indexing: search.run.progress.isIndexing, searching: search.run.isSearching) }
  }

  /// Puts the keyboard in the field, for Edit > Find > Search All Projects and View > Search.
  func focus() { item.beginSearchInteraction() }

  @objc private func queryChanged(_ sender: NSSearchField) {
    let typed = sender.stringValue
    guard typed != lastTyped else { return }

    lastTyped = typed
    pickedTyped = nil
    run.search(typed)

    if run.words.isEmpty { popover.close() }
  }

  /// The first ten results with the window's project first, then Show All Results. A spinner, the indexing line or No Results
  /// stands in when there are none. The popover opens with the spinner while a query's first results are still coming.
  private func show(_ found: SearchRun.Found, indexing: Bool, searching: Bool) {
    let shown = found.groups.prefix(Self.limit)
    let here = shown.filter { $0.project == run.project }.map(Line.result)
    let other = shown.filter { $0.project != run.project }.map(Line.result)
    var note: [Line] = []

    if shown.isEmpty, searching {
      note = [.loading]
    } else if shown.isEmpty {
      note = [.note(indexing ? String(localized: .searchIndexing(done: run.progress.done.formatted(), total: run.progress.total.formatted())) : String(localized: .searchNoResults))]
    }

    let selected = table.selectedRow
    lines = here + (other.isEmpty ? [] : [.header(String(localized: .searchOtherProjects))] + other) + note + [.showAll]
    table.reloadData()
    let height = (0..<lines.count).reduce(0) { $0 + tableView(table, heightOfRow: $1) }
    popover.contentSize = NSSize(width: Self.width, height: min(height + 12, 440))

    if searching, !run.typed.isEmpty, run.typed != pickedTyped { showPopover() }

    guard found.typed != listedTyped else { return select(lines.indices.contains(selected) && isPickable(lines[selected]) ? selected : -1) }

    listedTyped = found.typed
    select(lines.firstIndex { isPickable($0) } ?? -1)
    guard !found.typed.isEmpty, found.typed != pickedTyped else { return }

    showPopover()
  }

  private func showPopover() {
    guard !popover.isShown, !host.showsSearchList, item.searchField.window != nil else { return }

    popover.show(relativeTo: item.searchField.bounds, of: item.searchField, preferredEdge: .minY)
  }

  private func select(_ row: Int) {
    guard row >= 0 else { return table.deselectAll(nil) }

    table.selectRowIndexes([row], byExtendingSelection: false)
    table.scrollRowToVisible(row)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    // Command-Return has no key binding, so it arrives as `noop:`.
    if let event = NSApp.currentEvent, event.type == .keyDown, [36, 76].contains(event.keyCode), event.modifierFlags.contains(.command) {
      showAll()
      return true
    }

    switch commandSelector {
    case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
      // With the Search list showing, Down moves into it.
      if host.showsSearchList {
        guard commandSelector == #selector(NSResponder.moveDown(_:)) else { return false }

        host.showSearchList()
        return true
      }

      // Down brings back the last results a pick or Esc closed.
      if !popover.isShown, !run.words.isEmpty, commandSelector == #selector(NSResponder.moveDown(_:)) {
        showPopover()
        return true
      }

      guard popover.isShown else { return false }

      let step = commandSelector == #selector(NSResponder.moveUp(_:)) ? -1 : 1
      var row = table.selectedRow + step

      while lines.indices.contains(row), !isPickable(lines[row]) { row += step }

      if lines.indices.contains(row) { select(row) }

      return true
    case #selector(NSResponder.insertNewline(_:)):
      guard popover.isShown, table.selectedRow >= 0 else { return false }

      open(table.selectedRow)
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      guard popover.isShown else { return false }

      // A query still running must not open it again.
      pickedTyped = lastTyped
      popover.close()
      return true
    default:
      return false
    }
  }

  private func isPickable(_ line: Line) -> Bool {
    switch line {
    case .result, .showAll: true
    case .header, .note, .loading: false
    }
  }

  @objc private func openClicked(_ sender: Any?) {
    if lines.indices.contains(table.clickedRow), isPickable(lines[table.clickedRow]) { open(table.clickedRow) }
  }

  private func open(_ index: Int) {
    guard case .result(let group) = lines[index] else { return showAll() }

    pickedTyped = lastTyped
    popover.close()
    run.open(group.target)
  }

  private func showAll() {
    pickedTyped = lastTyped
    popover.close()
    host.showSearchList()
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

  func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
    if case .header = lines[row] { true } else { false }
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { isPickable(lines[row]) }

  /// The field keeps the keyboard, so the popover is never key; the selection still draws in the accent color.
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { EmphasizedRowView() }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 28 }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let identifier = NSUserInterfaceItemIdentifier("searchResult")
    let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SearchResultCell ?? SearchResultCell(identifier)

    switch lines[row] {
    case .header(let text): cell.show(icon: nil, title: NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]), detail: "")
    case .note(let text): cell.show(icon: nil, title: NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.tertiaryLabelColor]), detail: "")
    case .loading:
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.startAnimation(nil)
      let row = NSView()
      spinner.translatesAutoresizingMaskIntoConstraints = false
      row.addSubview(spinner)
      NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: row.centerXAnchor), spinner.centerYAnchor.constraint(equalTo: row.centerYAnchor)])
      return row
    case .showAll: cell.show(icon: nil, title: NSAttributedString(string: String(localized: .searchShowAll), attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.labelColor]), detail: "\u{2318}\u{21A9}")
    case .result(let group):
      let title = group.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? group.title
      cell.show(icon: SearchRun.icon(of: group.target), title: run.emphasized(title, size: NSFont.systemFontSize), detail: run.detail(of: group))
    }

    return cell
  }
}

final class EmphasizedRowView: NSTableRowView {
  override var isEmphasized: Bool {
    get { true }
    set {}
  }
}

/// One line: a kind icon, the title, and dimmed text at the right edge. A selected row's text reads in the selection's own colors.
final class SearchResultCell: NSTableCellView {
  private let icon = NSImageView()
  private let title = NSTextField(labelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private var titleText = NSAttributedString()
  private var leading: NSLayoutConstraint?

  init(_ identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
    icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
    icon.contentTintColor = .secondaryLabelColor
    detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    detail.textColor = .tertiaryLabelColor

    for label in [title, detail] {
      label.maximumNumberOfLines = 1
      label.cell?.usesSingleLineMode = true
    }

    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    detail.lineBreakMode = .byTruncatingHead
    detail.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    detail.setContentHuggingPriority(.required, for: .horizontal)

    for view in [icon, title, detail] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),
      title.centerYAnchor.constraint(equalTo: centerYAnchor),
      detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
      detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
      detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.5)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SearchResultCell is built in code") }

  /// A row with no icon starts its title at the icon's place.
  func show(icon image: NSImage?, title text: NSAttributedString, detail: String) {
    icon.image = image
    icon.isHidden = image == nil
    leading?.isActive = false
    leading = image == nil ? title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4) : title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)
    leading?.isActive = true
    // A paragraph style in the attributed title replaces the label's own line break mode, so the ellipsis goes in the text.
    let truncating = NSMutableParagraphStyle()
    truncating.lineBreakMode = .byTruncatingTail
    let shown = NSMutableAttributedString(attributedString: text)
    shown.addAttribute(.paragraphStyle, value: truncating, range: NSRange(location: 0, length: shown.length))
    titleText = shown
    self.detail.stringValue = detail
    showColors()
  }

  override var backgroundStyle: NSView.BackgroundStyle {
    didSet { showColors() }
  }

  private func showColors() {
    let selected = backgroundStyle == .emphasized
    icon.contentTintColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
    detail.textColor = selected ? .alternateSelectedControlTextColor : .tertiaryLabelColor

    guard selected else { return title.attributedStringValue = titleText }

    let shown = NSMutableAttributedString(attributedString: titleText)
    shown.addAttribute(.foregroundColor, value: NSColor.alternateSelectedControlTextColor, range: NSRange(location: 0, length: shown.length))
    title.attributedStringValue = shown
  }
}
