import AppKit

/// A project window's toolbar search field and the popover of results under it. Up and Down move through the results while the
/// field keeps the keyboard, Return opens the selected one and Esc closes the popover.
@MainActor
final class SearchPopover: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSPopoverDelegate {
  private enum Line {
    case header(String)
    case row(SearchRow)
    case note(String)
  }

  let item: NSSearchToolbarItem
  private unowned let host: ProjectWindowController
  private let popover = NSPopover()
  private let table = NSTableView()
  private let scroll = NSScrollView()
  private var lines: [Line] = []
  private var words: [String] = []
  /// The field sends its text again when it loses the keyboard, which must not bring back a popover a result just closed.
  private var lastTyped = ""
  /// The stored text of the rows fetched so far, for their snippets.
  private var texts: [SearchTarget: String] = [:]
  private var wanted: Set<SearchTarget> = []
  private var searching: Task<Void, Never>?
  private var fetching: Task<Void, Never>?
  private var progress: SearchProgress { host.app.search.progress }
  private static let width = 460.0

  init(identifier: NSToolbarItem.Identifier, host: ProjectWindowController) {
    item = NSSearchToolbarItem(itemIdentifier: identifier)
    self.host = host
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
    column.width = Self.width
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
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
    popover.delegate = self

    keepCurrent(self) { search in
      _ = search.progress.done

      if search.popover.isShown { search.reload() }
    }
  }

  /// Puts the keyboard in the field, for Edit > Find > Search All Projects.
  func focus() { item.beginSearchInteraction() }

  @objc private func queryChanged(_ sender: NSSearchField) {
    let typed = sender.stringValue
    guard typed != lastTyped else { return }

    lastTyped = typed
    searching?.cancel()
    words = SearchResults.words(typed)

    guard !words.isEmpty else {
      lines = []
      return popover.close()
    }

    let project = host.project.path
    let windows = host.app.openProjects.compactMap { host.app.window(for: $0) }
    var roots = Set<URL>()
    let walks = windows.compactMap { window in window.files.map { (root: $0.root, project: window.project) } }.filter { roots.insert($0.root).inserted }

    searching = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }

      var hits: [SearchHit] = []

      do {
        hits = try await SearchSpotlight.hits(typed)
      } catch is CancellationError {
        return
      } catch {
        log.error("Search failed: \(error.localizedDescription, privacy: .public)")
      }

      var files: [SearchHit] = []
      let skipped = FileSidebar.skippedNames

      for walk in walks {
        let ignored = await gitIgnoredPaths(root: walk.root)
        let found = await Task.detached(priority: .userInitiated) { SearchResults.files(typed, root: walk.root, skipped: skipped, ignored: ignored) }.value
        files += found.map { SearchHit(target: .file(path: $0.path), project: walk.project.path, title: $0.lastPathComponent, date: nil) }
      }

      guard !Task.isCancelled, let self else { return }

      show(SearchResults.rows(files + hits, project: project))
    }
  }

  private func show(_ rows: (here: [SearchRow], other: [SearchRow])) {
    let projectName = projectTitle(host.project, scratch: host.app.workspace.scratchDirectory)
    lines = (rows.here.isEmpty ? [] : [.header(projectName)] + rows.here.map(Line.row)) + (rows.other.isEmpty ? [] : [.header(String(localized: .searchOtherProjects))] + rows.other.map(Line.row))
    texts = [:]
    wanted = []
    fetching?.cancel()
    reload()
    select(lines.firstIndex { if case .row = $0 { true } else { false } } ?? -1)
    guard !popover.isShown, item.searchField.window != nil else { return }

    popover.show(relativeTo: item.searchField.bounds, of: item.searchField, preferredEdge: .minY)
  }

  /// The lines with the indexing note or No Results after them, at a height that fits them up to a limit.
  private func reload() {
    var shown = lines.filter { if case .note = $0 { false } else { true } }

    if progress.isIndexing {
      shown.append(.note(String(localized: .searchIndexing(done: progress.done.formatted(), total: progress.total.formatted()))))
    } else if shown.isEmpty {
      shown.append(.note(String(localized: .searchNoResults)))
    }

    let selected = table.selectedRow
    lines = shown
    table.reloadData()

    if selected >= 0, selected < lines.count { table.selectRowIndexes([selected], byExtendingSelection: false) }

    let height = (0..<lines.count).reduce(0) { $0 + tableView(table, heightOfRow: $1) }
    popover.contentSize = NSSize(width: Self.width, height: min(max(height, 30), 440))
  }

  private func select(_ row: Int) {
    guard row >= 0 else { return table.deselectAll(nil) }

    table.selectRowIndexes([row], byExtendingSelection: false)
    table.scrollRowToVisible(row)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    switch commandSelector {
    case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
      // Down brings back the last results a pick or Esc closed.
      if !popover.isShown, !lines.isEmpty, commandSelector == #selector(NSResponder.moveDown(_:)) {
        popover.show(relativeTo: item.searchField.bounds, of: item.searchField, preferredEdge: .minY)
        return true
      }

      guard popover.isShown else { return false }

      let step = commandSelector == #selector(NSResponder.moveUp(_:)) ? -1 : 1
      var row = table.selectedRow + step

      while lines.indices.contains(row), !isRow(row) { row += step }

      if lines.indices.contains(row) { select(row) }

      return true
    case #selector(NSResponder.insertNewline(_:)):
      guard popover.isShown, isRow(table.selectedRow) else { return false }

      open(table.selectedRow)
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      guard popover.isShown else { return false }

      popover.close()
      return true
    default:
      return false
    }
  }

  private func isRow(_ index: Int) -> Bool {
    guard lines.indices.contains(index), case .row = lines[index] else { return false }

    return true
  }

  @objc private func openClicked(_ sender: Any?) {
    if isRow(table.clickedRow) { open(table.clickedRow) }
  }

  /// Opens the row, with the typed words in the Find bar as a phrase when the turn holds them as one, else only the first word.
  private func open(_ index: Int) {
    guard case .row(let row) = lines[index] else { return }

    let phrase = words.joined(separator: " ")
    let holdsPhrase = texts[row.target]?.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    popover.close()
    host.app.search.open(row.target, query: holdsPhrase ? phrase : words.first, from: host)
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

  func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
    if case .header = lines[row] { true } else { false }
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { isRow(row) }

  /// The field keeps the keyboard, so the popover is never key; the selection still draws in the accent color.
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { EmphasizedRowView() }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    if case .row = lines[row] { 52 } else { 24 }
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    switch lines[row] {
    case .header(let title), .note(let title):
      let identifier = NSUserInterfaceItemIdentifier("searchLine")
      let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SearchLineCell ?? SearchLineCell(identifier)
      cell.show(title, isNote: { if case .note = lines[row] { true } else { false } }())
      return cell
    case .row(let result):
      let identifier = NSUserInterfaceItemIdentifier("searchRow")
      let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SearchRowCell ?? SearchRowCell(identifier)
      cell.show(title: result.title, detail: detail(of: result), snippet: snippet(of: result))
      return cell
    }
  }

  /// The date and the number of matching turns, and for another project's row, the project.
  private func detail(of row: SearchRow) -> String {
    let project = row.project == host.project.path ? nil : projectTitle(URL(filePath: row.project), scratch: host.app.workspace.scratchDirectory)
    let turns = row.turns > 1 ? String(localized: .searchTurns(count: row.turns)) : nil
    let date = row.date?.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    return [project, turns, date].compactMap { $0 }.joined(separator: " \u{B7} ")
  }

  /// A file's path in its project; anything else's stored text around the first match, fetched the first time its row shows.
  private func snippet(of row: SearchRow) -> NSAttributedString {
    var text = ""

    if case .file(let path) = row.target {
      text = String(path.dropFirst(row.project.count + 1))
    } else if let stored = texts[row.target] {
      text = stored
    } else {
      want(row.target)
    }

    let cut = SearchResults.snippet(text, words: words)
    let shown = NSMutableAttributedString(string: cut.text, attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor])

    for match in cut.matches { shown.addAttributes([.font: NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor], range: NSRange(match, in: cut.text)) }

    return shown
  }

  /// Fetches the text of rows that came on screen, together once the table has drawn them.
  private func want(_ target: SearchTarget) {
    wanted.insert(target)
    guard fetching == nil else { return }

    fetching = Task { [weak self] in
      await Task.yield()
      guard let self, !Task.isCancelled else { return }

      let targets = Array(wanted)
      wanted = []

      do {
        let found = try await SearchSpotlight.texts(of: targets)
        guard !Task.isCancelled else { return }

        for target in targets { texts[target] = found[target] ?? "" }
      } catch {
        if !(error is CancellationError) { log.error("Search snippets failed: \(error.localizedDescription, privacy: .public)") }
      }

      fetching = nil
      guard !Task.isCancelled else { return }

      let rows = IndexSet(lines.indices.filter { index in
        guard case .row(let row) = lines[index] else { return false }

        return targets.contains(row.target)
      })
      table.reloadData(forRowIndexes: rows, columnIndexes: [0])
    }
  }
}

private final class EmphasizedRowView: NSTableRowView {
  override var isEmphasized: Bool {
    get { true }
    set {}
  }
}

/// A section's name, or the indexing and No Results line.
private final class SearchLineCell: NSTableCellView {
  private let label = NSTextField(labelWithString: "")

  init(_ identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
    label.translatesAutoresizingMaskIntoConstraints = false
    label.lineBreakMode = .byTruncatingTail
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
      label.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SearchLineCell is built in code") }

  func show(_ text: String, isNote: Bool) {
    label.stringValue = text
    label.font = isNote ? .systemFont(ofSize: NSFont.smallSystemFontSize) : .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
    label.textColor = isNote ? .tertiaryLabelColor : .secondaryLabelColor
  }
}

/// A result: its title with the date and count at the right, and its snippet under them.
private final class SearchRowCell: NSTableCellView {
  private let title = NSTextField(labelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private let snippet = NSTextField(labelWithString: "")
  private var snippetText = NSAttributedString()

  init(_ identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
    title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    detail.textColor = .secondaryLabelColor
    detail.setContentCompressionResistancePriority(.required, for: .horizontal)
    snippet.lineBreakMode = .byTruncatingTail
    snippet.maximumNumberOfLines = 1
    snippet.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    for label in [title, detail, snippet] {
      label.translatesAutoresizingMaskIntoConstraints = false
      addSubview(label)
    }

    NSLayoutConstraint.activate([
      title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      title.topAnchor.constraint(equalTo: topAnchor, constant: 7),
      detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
      detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
      snippet.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      snippet.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      snippet.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SearchRowCell is built in code") }

  func show(title: String, detail: String, snippet: NSAttributedString) {
    self.title.stringValue = title.split(whereSeparator: \.isNewline).first.map(String.init) ?? title
    self.detail.stringValue = detail
    snippetText = snippet
    showSnippet()
  }

  private func showSnippet() {
    guard backgroundStyle == .emphasized else { return snippet.attributedStringValue = snippetText }

    let selected = NSMutableAttributedString(attributedString: snippetText)
    selected.addAttribute(.foregroundColor, value: NSColor.alternateSelectedControlTextColor, range: NSRange(location: 0, length: selected.length))
    snippet.attributedStringValue = selected
  }

  /// A selected row's text reads in the selection's own colors.
  override var backgroundStyle: NSView.BackgroundStyle {
    didSet {
      let selected = backgroundStyle == .emphasized
      title.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
      detail.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
      showSnippet()
    }
  }
}
