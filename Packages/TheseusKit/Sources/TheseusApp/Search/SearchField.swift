import AppKit
import ConversationKit
import TheseusCore

/// A project window's toolbar search field. Its suggestions list the first ten results, the window's project first, then Show All
/// Results. Command-Return opens the Search list; while the sidebar shows that list, the field drives it and offers no suggestions.
@MainActor
final class SearchField: NSObject, NSSearchFieldDelegate, NSTextSuggestionsDelegate {
  enum Suggestion: Hashable {
    case result(SearchTarget)
    case showAll
  }

  typealias SuggestionItemType = Suggestion

  let item: NSSearchToolbarItem
  private unowned let host: ProjectWindowController
  private let run: SearchRun
  /// The handler of the field's latest request, which gets the results again as they come in.
  private var respond: ((ItemResponse) -> Void)?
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
    item.searchField.suggestionsDelegate = self
    item.searchField.target = self
    item.searchField.action = #selector(queryChanged(_:))

    keepCurrent(self) { field in
      let response = field.response()
      field.respond?(response)
    }
    // The Search list's field shares the query.
    keepCurrent(self) { field in
      let searchField = field.item.searchField
      guard searchField.stringValue != field.run.typed, searchField.currentEditor() == nil else { return }

      searchField.stringValue = field.run.typed
    }
  }

  @objc private func queryChanged(_ sender: NSSearchField) { run.search(sender.stringValue) }

  func textField(_ textField: NSTextField, provideUpdatedSuggestions responseHandler: @escaping (ItemResponse) -> Void) {
    guard !host.showsSearchList else {
      respond = nil
      return responseHandler(ItemResponse())
    }

    run.search(textField.stringValue)
    respond = responseHandler
    responseHandler(response())
  }

  func textField(_ textField: NSTextField, textCompletionFor item: Item) -> String? { nil }

  func textField(_ textField: NSTextField, didSelect item: Item) {
    respond = nil

    switch item.representedValue {
    case .result(let target): run.open(target)
    case .showAll: host.showSearchList()
    }
  }

  func controlTextDidEndEditing(_ obj: Notification) { respond = nil }

  /// The results so far, marked intermediate while the query runs. With none, Show All Results sits under the indexing line or
  /// No Results.
  private func response() -> ItemResponse {
    let found = run.found
    let searching = run.isSearching
    let indexing = run.progress.isIndexing
    guard !run.words.isEmpty else { return ItemResponse() }

    let shown = found.groups.prefix(Self.limit)
    let here = shown.filter { $0.project == run.project }.map(suggestion)
    let other = shown.filter { $0.project != run.project }.map(suggestion)
    var note: String?

    if shown.isEmpty, !searching {
      note = indexing ? String(localized: .searchIndexing(done: run.progress.done.formatted(), total: run.progress.total.formatted())) : String(localized: .searchNoResults)
    }

    var sections = here.isEmpty ? [] : [ItemSection(items: here)]

    if !other.isEmpty { sections.append(ItemSection(title: String(localized: .searchOtherProjects), items: other)) }

    sections.append(ItemSection(title: note, items: [Item(representedValue: .showAll, title: String(localized: .searchShowAll))]))
    var response = ItemResponse(itemSections: sections)
    response.phase = searching ? .intermediate : .final
    response.preferredHighlight = .firstSelectableItem
    return response
  }

  /// A result's first line with the typed words in bold, its kind icon, and its date and other project at the trailing edge.
  private func suggestion(_ group: SearchGroup) -> Item {
    let line = group.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? group.title
    var title = AttributedString(line)

    for match in SearchResults.matches(of: run.words, in: line) {
      guard let range = Range(NSRange(match, in: line), in: title) else { continue }

      title[range].inlinePresentationIntent = .stronglyEmphasized
    }

    var item = Item(representedValue: .result(group.target), attributedTitle: title)
    item.secondaryTitle = run.detail(of: group)
    item.image = SearchRun.icon(of: group.target)
    return item
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    // Command-Return has no key binding, so it arrives as `noop:`.
    if let event = NSApp.currentEvent, event.type == .keyDown, [36, 76].contains(event.keyCode), event.modifierFlags.contains(.command) {
      host.showSearchList()
      return true
    }

    // With the Search list showing, Down moves into it.
    guard host.showsSearchList, commandSelector == #selector(NSResponder.moveDown(_:)) else { return false }

    host.showSearchList()
    return true
  }
}
