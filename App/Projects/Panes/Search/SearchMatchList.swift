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
        guard let fetched = texts.want(hit.target), !fetched.text.isEmpty else { return "" }

        // A turn's first part starts with its prompt, of which the index keeps the first 300 characters.
        let isPrompt = fetched.text.hasPrefix(fetched.prompt) && !SearchResults.matches(of: words(), in: fetched.prompt).isEmpty
        return isPrompt ? String(localized: .projectsSearchFromYou) : String(localized: .projectsSearchFromClaude)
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
    table.onOpen = { [unowned self] in open($0) }
    table.onSort = { [unowned self] in showRows() }
    texts.onFetch = { [unowned self] targets in table.reload(rowsWhere: { targets.contains($0.target) }, columnIds: ["match", "from"]) }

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

  /// Sorts the turns by the header's order and lists them; ties keep the newest first.
  private func showRows() {
    let newest = found.turns.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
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
