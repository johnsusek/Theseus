import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// The Search row's pane: everything the toolbar field's text finds in every project or the one picked, grouped by kind in one table, over the selected
/// thing's detail. Conversations match by title or project, messages through Spotlight, and the other kinds as their own rows match
/// the field. Each group lists its first few until Show All.
final class ProjectsSearchPane: NSSplitViewController, SectionPane {
  /// How many of a kind list before Show All, while every kind shows.
  private static let limit = 5
  private let services: AppServices
  private let matches = SearchMatches()
  /// The stored prompt start and text of the messages drawn so far, for their snippets and who wrote them.
  private let texts = SearchTexts()
  private let table = SearchResultsTable()
  private let detail: SearchDetail
  private let bar = PaneFilterBar([
    PaneFilter(id: "kind", label: String(localized: .projectsSearchKind), options: [PaneFilter.Option(value: "", title: String(localized: .projectsFilterAll))] + SearchKind.allCases.map { PaneFilter.Option(value: $0.rawValue, title: $0.title, symbol: $0.symbol) }),
    PaneFilter(id: "from", label: String(localized: .projectsSearchColumnFrom), options: [
      PaneFilter.Option(value: "", title: String(localized: .projectsFilterAll)),
      PaneFilter.Option(value: "you", title: String(localized: .projectsFilterFromYou), symbol: "person"),
      PaneFilter.Option(value: "claude", title: String(localized: .projectsFilterFromClaude), symbol: "sparkle")
    ], isTrailing: true)
  ])
  private var query = ""
  private var found = Found()
  /// The kinds whose groups list everything they found.
  private var expanded: Set<SearchKind> = []
  private var watching = 0
  /// The other sections, whose rows the results list.
  var sections: () -> [SearchableSection] = { [] }
  /// Show in picked a thing of another section, which shows that section with the thing selected.
  var onReveal: (ProjectsSection, AnyHashable) -> Void = { _, _ in }

  /// What the field's text found, by kind, with the line an empty table shows.
  private struct Found {
    var items: [SearchKind: [SearchItem]] = [:]
    var words: [String] = []
    var emptyText = ""
  }

  init(services: AppServices) {
    self.services = services
    detail = SearchDetail(services: services)
    super.init(nibName: nil, bundle: nil)
    table.bar = bar
    stack(table, over: detail, autosaveName: "ProjectsSearchPreview")
    table.onSelect = { [unowned self] in detail.show(table.selected) }
    table.onOpen = { [unowned self] in open($0) }
    table.onExpand = { [unowned self] kind in
      if expanded.remove(kind) == nil { expanded.insert(kind) }

      showRows()
    }
    table.menuItems = { [unowned self] in menuItems($0) }
    table.snippet = { [unowned self] in snippet($0) }
    bar.onChange = { [unowned self] in showRows() }
    texts.onFetch = { [unowned self] targets in
      // A message whose author was unknown lists or leaves once its text arrives.
      guard bar.value("from").isEmpty else { return showRows() }

      table.reloadSnippets { targets.contains($0.target) }
    }
    watch()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsSearchPane is built in code") }

  var scope: String? {
    didSet {
      guard scope != oldValue else { return }

      expanded = []
      watch()
    }
  }

  func count(in path: String?) -> Int? { nil }

  var rowTable: RowSelecting { table }

  var filterBar: PaneFilterBar? { bar }

  var subtitle: String { query.isEmpty ? "" : String(localized: .projectsSearchResults(count: matches.listedCount)) }

  func find(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespaces)
    guard text != query else { return }

    query = text
    expanded = []
    matches.search(text)
    watch()
  }

  /// The window closing lets the conversation shown go, and showing it again brings the selected one back.
  override func viewWillAppear() {
    super.viewWillAppear()
    detail.show(table.selected)
  }

  override func viewDidDisappear() {
    super.viewDidDisappear()
    detail.show(nil)
  }

  /// Finds the field's text again whenever what it searches changes.
  private func watch() {
    watching += 1
    keepCurrent(self, coalescing: .milliseconds(250)) { [generation = watching] pane in
      guard pane.watching == generation else { return }

      let found = pane.collect()
      // Outside this observation, so what the detail reads for the selection is not observed with the results.
      Task { @MainActor [weak pane] in
        guard let pane, pane.watching == generation else { return }

        pane.show(found)
      }
    }
  }

  private func collect() -> Found {
    let messages = matches.found
    let progress = services.search.progress
    var emptyText = String(localized: .searchNoResults)

    if query.isEmpty {
      emptyText = String(localized: .projectsSearchPrompt)
    } else if progress.isIndexing {
      emptyText = String(localized: .searchIndexing(done: progress.done.formatted(), total: progress.total.formatted()))
    }

    guard !query.isEmpty else { return Found(emptyText: emptyText) }

    let sessions = projectsLayout(services.workspace.projects, exists: listsProjectFolder).projects.flatMap(\.sessions).filter { session in
      session.rowTitle.localizedCaseInsensitiveContains(query) || session.project?.name.localizedCaseInsensitiveContains(query) == true
    }
    var items: [SearchKind: [SearchItem]] = [
      .conversations: sessions.sorted { $0.lastActive > $1.lastActive }.map(SearchItem.conversation),
      .messages: messages.turns.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }.map(SearchItem.message)
    ]

    for section in sections() {
      for item in section.searchItems(matching: query) { items[item.kind, default: []].append(item) }
    }

    if let scope { items = items.mapValues { $0.filter { $0.lists(in: scope) } } }

    return Found(items: items, words: messages.words, emptyText: emptyText)
  }

  private func show(_ found: Found) {
    if found.words != self.found.words { texts.reset() }

    self.found = found
    table.emptyText = found.emptyText
    showRows()
  }

  /// What the filter bar keeps of each kind: one kind or all, and only the messages of the author picked.
  private var listed: [SearchKind: [SearchItem]] {
    let kind = SearchKind(rawValue: bar.value("kind"))
    let from = bar.value("from")
    var kept = found.items.filter { kind == nil || $0.key == kind }

    if !from.isEmpty {
      kept[.messages] = kept[.messages]?.filter { item in
        guard case .message(let hit) = item else { return false }

        return isFromYou(hit) == (from == "you")
      }
    }

    return kept
  }

  /// Lists each kind's group over its first few, or over all of them once expanded or picked alone.
  private func showRows() {
    let isAlone = !bar.value("kind").isEmpty
    let kept = listed
    var rows: [SearchRow] = []
    bar.setEnabled("from", !isAlone || bar.value("kind") == SearchKind.messages.rawValue)

    for kind in SearchKind.allCases {
      guard let items = kept[kind], !items.isEmpty else { continue }

      let isCapped = !isAlone && items.count > Self.limit
      let isExpanded = expanded.contains(kind)
      rows.append(.group(kind, count: items.count, isExpanded: isCapped ? isExpanded : nil))
      rows += (isCapped && !isExpanded ? Array(items.prefix(Self.limit)) : items).map(SearchRow.item)
    }

    table.show(rows)
    let count = kept.values.reduce(0) { $0 + $1.count }

    if matches.listedCount != count { matches.listedCount = count }
  }

  /// The message's snippet with the words in bold, empty until its text arrives.
  private func snippet(_ hit: SearchHit) -> NSAttributedString {
    let cut = texts.want(hit.target).map { SearchResults.snippet($0.text, title: hit.title, words: found.words) } ?? (text: "", matches: [])
    return SearchTexts.emphasized(cut.text, matches: cut.matches, size: NSFont.systemFontSize, color: .secondaryLabelColor)
  }

  /// Whether the words matched in the turn's prompt, nil before its text arrives. A turn's first part starts with its prompt, of which
  /// the index keeps the first 300 characters.
  private func isFromYou(_ hit: SearchHit) -> Bool? {
    guard let fetched = texts.want(hit.target), !fetched.text.isEmpty else { return nil }

    return fetched.text.hasPrefix(fetched.prompt) && !SearchResults.matches(of: found.words, in: fetched.prompt).isEmpty
  }

  // MARK: Commands

  /// Opens the thing as its own section does. A message opens with the words in its Find bar, as a phrase when the turn holds them as
  /// one; a server or task shows in Run, where it starts and stops, and a configuration item in its own section.
  private func open(_ item: SearchItem) {
    switch item {
    case .conversation(let session):
      services.windows.showConversation(session)
    case .message(let hit):
      let phrase = found.words.joined(separator: " ")
      let holdsPhrase = found.words.count > 1 && texts[hit.target]?.text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) != nil
      services.search.open(hit.target, query: holdsPhrase ? phrase : found.words.first, from: nil)
    case .bookmark(let bookmark):
      services.open(bookmark.link, path: bookmark.path)
    case .libraryItem(let listed, _):
      services.open(listed)
    case .server:
      onReveal(.run, item.key)
    case .config(let section, _):
      onReveal(section, item.key)
    case .trigger(let trigger):
      guard let session = trigger.latestSession.flatMap(services.workspace.session) else { return NSSound.beep() }

      services.windows.showConversation(session)
    }
  }

  /// Open, then Show in the thing's own section where it has one.
  private func menuItems(_ item: SearchItem) -> [NSMenuItem] {
    let open = NSMenuItem(title: String(localized: .changesOpen), action: #selector(openItem(_:)), keyEquivalent: "")
    var items = [open]

    if let section = item.section {
      items.append(NSMenuItem(title: String(localized: .projectsSearchShowIn(section: section.title)), action: #selector(revealItem(_:)), keyEquivalent: ""))
    }

    for menuItem in items {
      menuItem.target = self
      menuItem.representedObject = item.id
    }

    return items
  }

  private func item(_ sender: NSMenuItem) -> SearchItem? {
    table.rows.lazy.compactMap(\.item).first { AnyHashable($0.id) == sender.representedObject as? AnyHashable }
  }

  @objc private func openItem(_ sender: NSMenuItem) {
    if let item = item(sender) { open(item) }
  }

  @objc private func revealItem(_ sender: NSMenuItem) {
    guard let item = item(sender), let section = item.section else { return }

    onReveal(section, item.key)
  }
}
