import AppKit
import TheseusCore

/// A row of the Search list: a result, or one matching turn of a conversation.
enum SearchListRow {
  enum ID: Hashable {
    case result(SearchTarget)
    case turn(SearchTarget)
  }

  case result(SearchGroup)
  case turn(SearchHit)

  var id: ID {
    switch self {
    case .result(let group): .result(group.target)
    case .turn(let hit): .turn(hit.target)
    }
  }
}

/// The sidebar's Search list: every result of its field's query, which the toolbar field shares, a conversation's matching turns under it with their snippets,
/// in this project or all projects. Option-clicking a disclosure triangle opens or closes every conversation.
final class SearchSidebar: SidebarListController<SearchListRow>, SidebarList, NSSearchFieldDelegate {
  private static let cellIdentifier = NSUserInterfaceItemIdentifier("searchListRow")
  var run: SearchRun?
  private var presented: (found: SearchRun.Found, scope: SearchRun.Scope, project: String)?
  let field: NSSearchField
  private let scope: NSSegmentedControl
  private let indexing: NSTextField
  private let indexingBar: NSProgressIndicator
  private var groups: [SearchGroup] = []
  /// Each project's results by path, in the order the results give, while the list shows all projects.
  private var projects: [(title: String, groups: [SearchGroup])]?
  private let texts = SearchTexts()
  private var isTogglingAll = false
  /// A small search field, as the list's own window shows it.
  var isCompact = false {
    didSet { field.controlSize = isCompact ? .small : .regular }
  }

  init() {
    let field = NSSearchField()
    let scope = NSSegmentedControl(labels: [String(localized: .searchThisProject), String(localized: .searchAllProjects)], trackingMode: .selectOne, target: nil, action: nil)
    let indexing = NSTextField(labelWithString: "")
    let indexingBar = NSProgressIndicator()
    self.field = field
    self.scope = scope
    self.indexing = indexing
    self.indexingBar = indexingBar
    super.init(label: String(localized: .sidebarSearch), empty: String(localized: .searchNoResults), opensOn: .selection, reopens: true, above: SearchSidebar.searchBar(field, scope), below: SearchSidebar.progressLine(indexing, indexingBar), id: \.id)
    showsEmpty = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SearchSidebar is built in code") }

  /// The field over the scope picker.
  private static func searchBar(_ field: NSSearchField, _ scope: NSSegmentedControl) -> NSView {
    let bar = NSView()

    for view in [field, scope] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      bar.addSubview(view)
    }

    NSLayoutConstraint.activate([
      field.topAnchor.constraint(equalTo: bar.topAnchor),
      field.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10),
      field.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
      scope.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
      scope.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10),
      scope.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
      scope.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -4)
    ])
    return bar
  }

  /// The indexing count with its bar beside it.
  private static func progressLine(_ indexing: NSTextField, _ indexingBar: NSProgressIndicator) -> NSView {
    let line = NSView()

    for view in [indexing, indexingBar] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      line.addSubview(view)
    }

    NSLayoutConstraint.activate([
      indexing.topAnchor.constraint(equalTo: line.topAnchor, constant: 4),
      indexing.bottomAnchor.constraint(equalTo: line.bottomAnchor, constant: -8),
      indexing.leadingAnchor.constraint(equalTo: line.leadingAnchor, constant: 12),
      indexingBar.leadingAnchor.constraint(equalTo: indexing.trailingAnchor, constant: 8),
      indexingBar.trailingAnchor.constraint(equalTo: line.trailingAnchor, constant: -12),
      indexingBar.centerYAnchor.constraint(equalTo: indexing.centerYAnchor)
    ])
    return line
  }

  override func loadView() {
    super.loadView()
    outline.menu = nil
    texts.onFetch = { [unowned self] targets in
      let rows = IndexSet((0..<outline.numberOfRows).filter { index in
        guard case .turn(let hit) = row(at: index) else { return false }

        return targets.contains(hit.target)
      })
      outline.reloadData(forRowIndexes: rows, columnIndexes: [0])
    }
    field.placeholderString = String(localized: .searchPlaceholder)
    field.sendsSearchStringImmediately = true
    field.delegate = self
    field.target = self
    field.action = #selector(queryChanged(_:))
    scope.target = self
    scope.action = #selector(pickScope(_:))
    scope.controlSize = .small
    scope.segmentDistribution = .fillEqually
    indexing.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    indexing.textColor = .tertiaryLabelColor
    indexing.setContentHuggingPriority(.required, for: .horizontal)
    indexingBar.style = .bar
    indexingBar.isIndeterminate = false
    indexingBar.controlSize = .small
    indexingBar.isHidden = true
  }

  func activate(_ activation: SidebarActivation) {
    guard let run else { return }

    keepCurrent(activation) { [weak self] _ in self?.follow(run) }
    keepCurrent(activation) { [weak self] _ in self?.showIndexing(run.progress) }
    keepCurrent(activation) { [weak self] _ in
      guard let self, field.stringValue != run.typed, field.currentEditor() == nil else { return }

      field.stringValue = run.typed
    }
  }

  @objc private func queryChanged(_ sender: NSSearchField) { run?.search(sender.stringValue) }

  /// Down and Return move from the field into the results.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard [#selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:))].contains(commandSelector), outline.numberOfRows > 0 else { return false }

    focusList()
    return true
  }

  /// Puts the keyboard in the field with its text selected, for Edit > Find > Search All Projects.
  func focusField() {
    view.window?.makeFirstResponder(field)
    field.currentEditor()?.selectAll(nil)
  }

  private func showIndexing(_ progress: SearchProgress) {
    indexing.stringValue = progress.isIndexing ? String(localized: .searchIndexing(done: progress.done.formatted(), total: progress.total.formatted())) : ""
    indexingBar.isHidden = !progress.isIndexing
    indexingBar.maxValue = Double(max(progress.total, 1))
    indexingBar.doubleValue = Double(progress.done)
  }

  /// Lists the run's results in its scope; All Projects puts each project's under its name, in the order the results give.
  private func follow(_ run: SearchRun) {
    let state = (found: run.found, scope: run.scope, project: run.project)
    guard presented?.found != state.found || presented?.scope != state.scope || presented?.project != state.project else { return }

    presented = state
    scope.selectedSegment = state.scope.rawValue
    groups = state.scope == .project ? state.found.groups.filter { $0.project == state.project } : state.found.groups
    projects = nil

    if state.scope == .all {
      var paths: [String] = []

      for group in groups where !paths.contains(group.project) { paths.append(group.project) }

      projects = paths.map { path in (run.projectName(path), groups.filter { $0.project == path }) }
    }

    texts.reset()
    relist()
    showsEmpty = groups.isEmpty && !state.found.typed.isEmpty
  }

  override func sections() -> [Section] {
    guard let projects else { return [Section(rows: groups.map(SearchListRow.result))] }

    return projects.map { Section($0.title, rows: $0.groups.map(SearchListRow.result)) }
  }

  override func children(of row: SearchListRow) -> [SearchListRow] {
    guard case .result(let group) = row else { return [] }

    return group.turns.map(SearchListRow.turn)
  }

  /// Puts the keyboard in the list with a result selected, or in the field while nothing is typed.
  override func focus() {
    guard run?.typed.isEmpty == false else { return focusField() }

    focusList()
  }

  private func focusList() {
    view.window?.makeFirstResponder(outline)
    guard outline.selectedRow < 0, let first = (0..<outline.numberOfRows).first(where: { row(at: $0) != nil }) else { return }

    outline.selectRowIndexes([first], byExtendingSelection: false)
  }

  @objc private func pickScope(_ sender: NSSegmentedControl) { run?.scope = SearchRun.Scope(rawValue: sender.selectedSegment) ?? .project }

  /// A turn opens itself; a conversation opens its newest matching turn.
  override func open(_ row: SearchListRow) {
    switch row {
    case .result(let group): run?.open(group.target)
    case .turn(let hit): run?.open(hit.target)
    }
  }

  /// A short date that leaves the narrow sidebar room for titles: "3w ago".
  private static func date(_ date: Date) -> String { date.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)) }

  // MARK: Outline

  /// Option-clicking a conversation's triangle opens or closes every conversation, as Xcode's Find navigator does.
  override func outlineViewItemDidExpand(_ notification: Notification) {
    super.outlineViewItemDidExpand(notification)
    toggleAll(expand: true, notification)
  }

  override func outlineViewItemDidCollapse(_ notification: Notification) {
    super.outlineViewItemDidCollapse(notification)
    toggleAll(expand: false, notification)
  }

  private func toggleAll(expand: Bool, _ notification: Notification) {
    guard !isTogglingAll, NSEvent.modifierFlags.contains(.option), case .result = row(forItem: notification.userInfo?["NSObject"]) else { return }

    isTogglingAll = true
    setOpen(expand) { row in if case .result = row { true } else { false } }
    isTogglingAll = false
  }

  override func cell(for row: SearchListRow, shown: NSView?) -> NSView? {
    guard let run else { return nil }

    let cell = shown as? SearchResultCell ?? outline.makeView(withIdentifier: Self.cellIdentifier, owner: nil) as? SearchResultCell ?? SearchResultCell(Self.cellIdentifier)
    let size = NSFont.systemFontSize

    switch row {
    case .result(let group):
      let title = Self.title(of: group)
      let count = group.turns.count > 1 ? String(localized: .searchTurns(count: group.turns.count)) : nil
      let detail = [count, group.date.map(Self.date)].compactMap { $0 }.joined(separator: " \u{B7} ")
      cell.show(icon: SearchRun.icon(of: group.target), title: NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.labelColor]), detail: detail)
    case .turn(let hit):
      let snippet = texts.want(hit.target).map { SearchResults.snippet($0.text, title: hit.title, words: run.words) } ?? (text: "", matches: [])
      cell.show(icon: nil, title: SearchTexts.emphasized(snippet.text, matches: snippet.matches, size: NSFont.smallSystemFontSize, color: .secondaryLabelColor), detail: hit.date.map(Self.date) ?? "")
    }

    return cell
  }

  /// A conversation's title; a turn's snippet starts mid-sentence, so typing skips it.
  override func typeSelectTitle(of row: SearchListRow) -> String? {
    guard case .result(let group) = row else { return nil }

    return Self.title(of: group)
  }

  private static func title(of group: SearchGroup) -> String { group.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? group.title }
}
