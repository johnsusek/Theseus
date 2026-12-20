import AppKit
import TheseusCore

/// The Search pane's columns, in order. The raw value is the column identifier and the sort key.
@MainActor
private enum SearchColumn: String, CaseIterable {
  case match, from, conversation, project, time

  var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }

  var title: String {
    switch self {
    case .match: String(localized: .projectsSearchColumnMatch)
    case .from: String(localized: .projectsSearchColumnFrom)
    case .conversation: String(localized: .projectsColumnConversation)
    case .project: String(localized: .projectsColumnProject)
    case .time: String(localized: .projectsSearchColumnTime)
    }
  }

  /// The narrowest width, which a column starts at; Match and Conversation then widen to fill the table.
  var width: (minimum: Double, fills: Bool) {
    switch self {
    case .match: (260, true)
    case .from: (56, false)
    case .conversation: (160, true)
    case .project: (90, false)
    case .time: (70, false)
    }
  }

  /// Whether a click on the header sorts by it at first ascending, nil for a column that does not sort.
  var sortsAscending: Bool? {
    switch self {
    case .match, .from: nil
    case .conversation, .project: true
    case .time: false
    }
  }
}

/// The Search pane's table: a row per turn whose prompt or replies hold the typed words, in bold, with who wrote them, newest first
/// until a header click sorts by another column.
final class SearchMatchTable: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
  private let table = ListTableView()
  private let empty = NSTextField(labelWithString: "")
  private let matches: SearchMatches
  private let progress: SearchProgress
  private var found = SearchMatches.Found()
  private var rows: [SearchHit] = []
  /// The stored prompt start and text of the turns fetched so far, for their snippets and who wrote them.
  private var texts: [SearchTarget: (prompt: String, text: String)] = [:]
  private var wanted: Set<SearchTarget> = []
  private var fetching: Task<Void, Never>?
  private var isReloading = false
  /// The selected row changed.
  var onSelect: (SearchHit?) -> Void = { _ in }
  /// A double-click or Return on a row, with the words to put in the Find bar.
  var onOpen: (SearchHit, String?) -> Void = { _, _ in }

  var selected: SearchHit? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

  init(matches: SearchMatches, progress: SearchProgress) {
    self.matches = matches
    self.progress = progress
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SearchMatchTable is built in code") }

  override func loadView() {
    for column in SearchColumn.allCases {
      let tableColumn = NSTableColumn(identifier: column.identifier)
      tableColumn.title = column.title
      tableColumn.minWidth = column.width.minimum
      tableColumn.width = column.width.minimum
      tableColumn.resizingMask = column.width.fills ? [.autoresizingMask, .userResizingMask] : .userResizingMask
      tableColumn.sortDescriptorPrototype = column.sortsAscending.map { NSSortDescriptor(key: column.rawValue, ascending: $0) }
      table.addTableColumn(tableColumn)
    }

    table.sortDescriptors = [NSSortDescriptor(key: SearchColumn.time.rawValue, ascending: false)]
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.autosaveName = "ProjectsSearch"
    table.autosaveTableColumns = true
    table.style = .inset
    table.usesAlternatingRowBackgroundColors = true
    table.rowHeight = 26
    table.dataSource = self
    table.delegate = self
    table.setAccessibilityLabel(String(localized: .projectsSectionSearch))
    table.target = self
    table.doubleAction = #selector(openClicked(_:))
    table.onReturn = { [unowned self] in open(row: table.selectedRow) }

    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    empty.font = .preferredFont(forTextStyle: .title3)
    empty.textColor = .secondaryLabelColor
    empty.translatesAutoresizingMaskIntoConstraints = false

    let container = NSView()
    container.addSubview(scroll)
    container.addSubview(empty)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: container.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      empty.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      empty.centerYAnchor.constraint(equalTo: container.centerYAnchor)
    ])
    view = container

    keepCurrent(self) { list in
      let found = list.matches.found
      // Outside this observation, so what the preview reads for the selection is not observed with the results.
      Task { @MainActor [weak list] in list?.show(found) }
    }
    keepCurrent(self) { list in list.showEmpty() }
  }

  /// "Search Conversations" before anything is typed, then No Results, or how far indexing has come while it runs.
  private func showEmpty() {
    let found = matches.found
    empty.isHidden = !found.turns.isEmpty

    if found.words.isEmpty {
      empty.stringValue = String(localized: .projectsSearchPrompt)
    } else if progress.isIndexing {
      empty.stringValue = String(localized: .searchIndexing(done: progress.done.formatted(), total: progress.total.formatted()))
    } else {
      empty.stringValue = String(localized: .searchNoResults)
    }
  }

  /// Lists a query's turns, keeping the selected one selected while it is still found.
  private func show(_ found: SearchMatches.Found) {
    guard found != self.found else { return }

    self.found = found
    texts = [:]
    wanted = []
    fetching?.cancel()
    fetching = nil
    showRows()
  }

  /// Sorts the turns by the header's order and lists them, reporting the selection only when it changed.
  private func showRows() {
    let kept = selected?.target
    let newest = found.turns.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    let descriptor = table.sortDescriptors.first
    let ascending = descriptor?.ascending ?? false

    // Ties keep the newest first.
    func sorted(by name: (SearchHit) -> String) -> [SearchHit] {
      newest.enumerated().sorted { first, second in
        let order = name(first.element).localizedStandardCompare(name(second.element))
        guard order != .orderedSame else { return first.offset < second.offset }

        return (order == .orderedAscending) == ascending
      }.map(\.element)
    }

    switch descriptor?.key.flatMap(SearchColumn.init(rawValue:)) {
    case .conversation?: rows = sorted { $0.title }
    case .project?: rows = sorted { URL(filePath: $0.project).lastPathComponent }
    default: rows = ascending ? newest.reversed() : newest
    }

    isReloading = true
    table.reloadData()
    let row = rows.firstIndex { $0.target == kept }
    table.selectRowIndexes(row.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)

    if let row { table.scrollRowToVisible(row) }

    isReloading = false

    if selected?.target != kept { onSelect(selected) }
  }

  // MARK: Opening

  @objc private func openClicked(_ sender: Any?) { open(row: table.clickedRow) }

  /// Opens the turn with the typed words in the Find bar as a phrase when the turn holds them as one, else only the first word.
  private func open(row: Int) {
    guard rows.indices.contains(row) else { return }

    let hit = rows[row]
    let phrase = found.words.joined(separator: " ")
    let holdsPhrase = found.words.count > 1 && texts[hit.target]?.text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    onOpen(hit, holdsPhrase ? phrase : found.words.first)
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let tableColumn, let column = SearchColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }

    let hit = rows[row]
    let fetched = texts[hit.target]

    if fetched == nil, column == .match || column == .from { want(hit.target) }

    if column == .match {
      let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? SearchResultCell ?? SearchResultCell(column.identifier)
      cell.show(icon: nil, title: snippet(fetched?.text, of: hit), detail: "")
      return cell
    }

    let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? TextCellView ?? TextCellView()
    cell.identifier = column.identifier

    switch column {
    case .match: break
    case .from:
      var from = ""

      if let fetched, !fetched.text.isEmpty {
        // A turn's first part starts with its prompt, of which the index keeps the first 300 characters.
        let isPrompt = fetched.text.hasPrefix(fetched.prompt) && !SearchResults.matches(of: found.words, in: fetched.prompt).isEmpty
        from = isPrompt ? String(localized: .projectsSearchFromYou) : String(localized: .projectsSearchFromClaude)
      }

      cell.show(from)
    case .conversation:
      cell.textField?.textColor = .labelColor
      cell.show(hit.title, tip: tooltipText(hit.title))
    case .project: cell.show(URL(filePath: hit.project).lastPathComponent, tip: (hit.project as NSString).abbreviatingWithTildeInPath)
    case .time:
      cell.textField?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
      cell.show(hit.date.map { updatedText($0, now: .now) } ?? "")
    }

    return cell
  }

  /// About a line of the turn's text around its first match, the typed words in bold.
  private func snippet(_ text: String?, of hit: SearchHit) -> NSAttributedString {
    let size = NSFont.systemFontSize
    let cut = text.map { SearchResults.snippet($0, title: hit.title, words: found.words) } ?? (text: "", matches: [])
    let shown = NSMutableAttributedString(string: cut.text, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.secondaryLabelColor])

    for match in cut.matches { shown.addAttributes([.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.labelColor], range: NSRange(match, in: cut.text)) }

    return shown
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
    tableColumn?.identifier == SearchColumn.conversation.identifier ? rows[row].title : nil
  }

  func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { showRows() }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isReloading else { return }

    onSelect(selected)
  }

  /// Fetches the text of turns that came on screen, together once the table has drawn them.
  private func want(_ target: SearchTarget) {
    wanted.insert(target)
    guard fetching == nil else { return }

    fetching = Task { [weak self] in
      await Task.yield()

      // Turns that come on screen during a fetch go in the next one.
      while let self, !Task.isCancelled, !wanted.isEmpty {
        let targets = wanted
        var fetched: [SearchTarget: (prompt: String, text: String)] = [:]
        wanted = []

        do {
          fetched = try await SearchSpotlight.turnTexts(of: Array(targets))
        } catch is CancellationError {
          return
        } catch {
          log.error("Search snippets failed: \(error.localizedDescription, privacy: .public)")
        }

        guard !Task.isCancelled else { return }

        // A turn whose text could not be fetched keeps empty text, so its row does not ask again on every draw.
        for target in targets { texts[target] = fetched[target] ?? ("", "") }

        let changed = IndexSet(rows.indices.filter { targets.contains(rows[$0].target) })
        let columns = IndexSet([SearchColumn.match, .from].map { table.column(withIdentifier: $0.identifier) })
        table.reloadData(forRowIndexes: changed, columnIndexes: columns)
      }

      guard !Task.isCancelled else { return }

      self?.fetching = nil
    }
  }
}
