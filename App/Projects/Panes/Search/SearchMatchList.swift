import AppKit
import TheseusCore

/// The Search pane's results: a row per turn whose prompt or replies hold the typed words, in bold, with who wrote them, newest first
/// until a header click sorts by another column.
@MainActor
final class SearchMatchList {
  let table: PaneTable<SearchHit>
  private let matches: SearchMatches
  private let progress: SearchProgress
  private var found = SearchMatches.Found()
  /// The stored prompt start and text of the turns fetched so far, for their snippets and who wrote them.
  private let texts: SearchTexts
  /// Return or a double-click on a row, with the words to put in the Find bar.
  var onOpen: (SearchHit, String?) -> Void = { _, _ in }
  /// All, From You or From Claude.
  let bar = PaneFilterBar([
    PaneFilter(id: "from", label: String(localized: .projectsSearchColumnFrom), options: [
      PaneFilter.Option(value: "", title: String(localized: .projectsFilterAll)),
      PaneFilter.Option(value: "you", title: String(localized: .projectsFilterFromYou)),
      PaneFilter.Option(value: "claude", title: String(localized: .projectsFilterFromClaude))
    ])
  ])

  init(matches: SearchMatches, progress: SearchProgress) {
    let texts = SearchTexts()
    // The columns read the query's words once the list exists to hold them.
    var words: () -> [String] = { [] }
    let columns: [PaneColumn<SearchHit>] = [
      PaneColumn(id: "match", title: String(localized: .projectsSearchColumnMatch), width: 260, fills: true, makeCell: { SearchResultCell(NSUserInterfaceItemIdentifier("match")) }, show: { cell, hit in
        let cut = texts.want(hit.target).map { SearchResults.snippet($0.text, title: hit.title, words: words()) } ?? (text: "", matches: [])
        (cell as? SearchResultCell)?.show(icon: nil, title: SearchTexts.emphasized(cut.text, matches: cut.matches, size: NSFont.systemFontSize, color: .secondaryLabelColor), detail: "")
      }),
      .text("from", String(localized: .projectsSearchColumnFrom), width: 56) { hit in
        guard let fromYou = SearchMatchList.isFromYou(texts.want(hit.target), words: words()) else { return "" }

        return fromYou ? String(localized: .projectsSearchFromYou) : String(localized: .projectsSearchFromClaude)
      },
      .text("conversation", String(localized: .projectsColumnConversation), width: 160, fills: true, sortsAscending: true, style: { $0.textColor = .labelColor }, tip: { tooltipText($0.title) }) { $0.title },
      .text("project", String(localized: .projectsColumnProject), width: 90, sortsAscending: true, tip: { ($0.project as NSString).abbreviatingWithTildeInPath }) { URL(filePath: $0.project).lastPathComponent },
      .text("time", String(localized: .projectsSearchColumnTime), width: 70, sortsAscending: false, style: { $0.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }) { hit in
        hit.date.map { updatedText($0, now: .now) } ?? ""
      }
    ]

    self.matches = matches
    self.progress = progress
    self.texts = texts
    table = PaneTable(columns, autosaveName: "ProjectsSearch", label: String(localized: .projectsSectionSearch), empty: "", order: NSSortDescriptor(key: "time", ascending: false), id: { $0.target }, typeSelect: \.title)
    words = { [unowned self] in found.words }
    table.bar = bar
    table.onOpen = { [unowned self] in open($0) }
    table.onSort = { [unowned self] in showRows() }
    bar.onChange = { [unowned self] in showRows() }
    texts.onFetch = { [unowned self] targets in
      // A turn whose author was unknown lists or leaves once its text arrives.
      guard bar.value("from").isEmpty else { return showRows() }

      table.reload(rowsWhere: { targets.contains($0.target) }, columnIds: ["match", "from"])
    }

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

    if found.words.isEmpty {
      table.emptyText = String(localized: .projectsSearchPrompt)
    } else if progress.isIndexing {
      table.emptyText = String(localized: .searchIndexing(done: progress.done.formatted(), total: progress.total.formatted()))
    } else {
      table.emptyText = String(localized: .searchNoResults)
    }
  }

  /// Lists a query's turns, keeping the selected one selected while it is still found.
  private func show(_ found: SearchMatches.Found) {
    guard found != self.found else { return }

    self.found = found
    texts.reset()
    showRows()
  }

  /// Whether the typed words matched in the turn's prompt, nil before its text arrives. A turn's first part starts with its prompt, of
  /// which the index keeps the first 300 characters.
  private static func isFromYou(_ fetched: (prompt: String, text: String)?, words: [String]) -> Bool? {
    guard let fetched, !fetched.text.isEmpty else { return nil }

    return fetched.text.hasPrefix(fetched.prompt) && !SearchResults.matches(of: words, in: fetched.prompt).isEmpty
  }

  /// Sorts the turns the filter bar leaves by the header's order and lists them; ties keep the newest first. While the bar picks an
  /// author, a turn lists once its text arrives and shows who wrote it.
  private func showRows() {
    let from = bar.value("from")
    let kept = from.isEmpty ? found.turns : found.turns.filter { Self.isFromYou(texts.want($0.target), words: found.words) == (from == "you") }
    let newest = kept.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    let order = table.order
    let ascending = order?.ascending ?? false

    func sorted(by name: (SearchHit) -> String) -> [SearchHit] {
      newest.enumerated().sorted { first, second in
        let result = name(first.element).localizedStandardCompare(name(second.element))
        guard result != .orderedSame else { return first.offset < second.offset }

        return (result == .orderedAscending) == ascending
      }.map(\.element)
    }

    switch order?.key {
    case "conversation": table.show(sorted { $0.title })
    case "project": table.show(sorted { URL(filePath: $0.project).lastPathComponent })
    default: table.show(ascending ? newest.reversed() : newest)
    }
  }

  /// Opens the turn with the typed words in the Find bar as a phrase when the turn holds them as one, else only the first word.
  private func open(_ hit: SearchHit) {
    let phrase = found.words.joined(separator: " ")
    let holdsPhrase = found.words.count > 1 && texts[hit.target]?.text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    onOpen(hit, holdsPhrase ? phrase : found.words.first)
  }
}
