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
  private let results = SearchResultsPopover(table: NSTableView())
  private var table: NSTableView { results.table }
  private var popover: NSPopover { results.popover }
  private var lines: [Line] = []
  /// The field sends its text again when it loses the keyboard, which must not bring back a popover a result just closed.
  private var lastTyped = ""
  /// The query whose results the table lists; new results select their first row and open the popover.
  private var listedTyped = ""
  /// The field's text when a pick closed the popover, whose results must not open it again when they come in late.
  private var pickedTyped: String?
  private static let limit = 10

  init(identifier: NSToolbarItem.Identifier, host: ProjectWindowController) {
    item = NSSearchToolbarItem(itemIdentifier: identifier)
    self.host = host
    run = host.searchRun
    super.init()
    let title = String(localized: .toolbarSearch)
    item.label = title
    item.paletteLabel = title
    item.toolTip = withShortcut(title, #selector(ProjectWindowController.searchAllProjects(_:)))
    item.preferredWidthForSearchField = 220
    item.searchField.placeholderString = String(localized: .searchPlaceholder)
    item.searchField.sendsSearchStringImmediately = true
    item.searchField.delegate = self
    item.searchField.target = self
    item.searchField.action = #selector(queryChanged(_:))

    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(openClicked(_:))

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
    results.fit(rows: lines.count, maxHeight: 440)

    if searching, !run.typed.isEmpty, run.typed != pickedTyped { showPopover() }

    guard found.typed != listedTyped else { return results.select(lines.indices.contains(selected) && isPickable(lines[selected]) ? selected : -1) }

    listedTyped = found.typed
    results.select(lines.firstIndex { isPickable($0) } ?? -1)
    guard !found.typed.isEmpty, found.typed != pickedTyped else { return }

    showPopover()
  }

  private func showPopover() {
    guard !popover.isShown, !host.showsSearchList, item.searchField.window != nil else { return }

    popover.show(relativeTo: item.searchField.bounds, of: item.searchField, preferredEdge: item.searchField.isFlipped ? .maxY : .minY)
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

      if lines.indices.contains(row) { results.select(row) }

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

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { results.rowHeight }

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
