import AppKit
import TheseusCore

/// The sidebar's Search list: every result of its field's query, which the toolbar field shares, a conversation's matching turns under it with their snippets,
/// in this project or all projects. Option-clicking a disclosure triangle opens or closes every conversation.
final class SearchSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
  /// An outline row: a project's header, a result, or one matching turn of a conversation.
  private final class Item {
    enum Kind {
      case header(String)
      case result(SearchGroup)
      case turn(SearchHit)
    }

    let kind: Kind
    var children: [Item] = []

    init(_ kind: Kind, children: [Item] = []) {
      self.kind = kind
      self.children = children
    }
  }

  var run: SearchRun?
  private var presented: (found: SearchRun.Found, scope: SearchRun.Scope, project: String)?
  let field = NSSearchField()
  let outline = SearchOutlineView()
  private let scope = NSSegmentedControl(labels: [String(localized: .searchThisProject), String(localized: .searchAllProjects)], trackingMode: .selectOne, target: nil, action: nil)
  private let indexing = NSTextField(labelWithString: "")
  private let indexingBar = NSProgressIndicator()
  private let empty = NSTextField(labelWithString: String(localized: .searchNoResults))
  private var items: [Item] = []
  /// The stored text of the turns fetched so far, for their snippets.
  private var texts: [SearchTarget: String] = [:]
  private var wanted: Set<SearchTarget> = []
  private var fetching: Task<Void, Never>?
  private var isTogglingAll = false

  override func loadView() {
    outline.configureSidebar(column: "result", for: self, label: String(localized: .sidebarSearch))
    outline.backgroundColor = .clear
    outline.rowSizeStyle = .default
    outline.target = self
    outline.action = #selector(clickRow(_:))
    outline.onReturn = { [unowned self] in open(row: outline.selectedRow) }

    let scroll = outline.sidebarScrollView()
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
    empty.textColor = .secondaryLabelColor
    empty.alignment = .center

    let root = NSView()

    for view in [field, scope, scroll, indexing, indexingBar, empty] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }

    NSLayoutConstraint.activate([
      field.topAnchor.constraint(equalTo: root.topAnchor),
      field.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
      field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
      scope.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
      scope.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
      scope.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
      scroll.topAnchor.constraint(equalTo: scope.bottomAnchor, constant: 4),
      scroll.bottomAnchor.constraint(equalTo: indexing.topAnchor, constant: -4),
      indexing.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
      indexing.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
      indexingBar.leadingAnchor.constraint(equalTo: indexing.trailingAnchor, constant: 8),
      indexingBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
      indexingBar.centerYAnchor.constraint(equalTo: indexing.centerYAnchor),
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
      empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16)
    ])
    view = root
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
    let groups = state.found.groups
    let listed = state.scope == .project ? groups.filter { $0.project == state.project } : groups
    let results = { (groups: [SearchGroup]) in groups.map { group in Item(.result(group), children: group.turns.map { Item(.turn($0)) }) } }

    if state.scope == .project {
      items = results(listed)
    } else {
      var projects: [String] = []

      for group in listed where !projects.contains(group.project) { projects.append(group.project) }

      items = projects.map { path in Item(.header(run.projectName(path)), children: results(listed.filter { $0.project == path })) }
    }

    texts = [:]
    wanted = []
    fetching?.cancel()
    fetching = nil
    outline.reloadData()
    outline.expandItem(nil, expandChildren: true)
    empty.isHidden = !items.isEmpty || state.found.typed.isEmpty
  }

  /// Puts the keyboard in the list with a result selected, or in the field while nothing is typed.
  func focus() {
    guard run?.typed.isEmpty == false else { return focusField() }

    focusList()
  }

  private func focusList() {
    view.window?.makeFirstResponder(outline)
    guard outline.selectedRow < 0, let first = (0..<outline.numberOfRows).first(where: { outline.isSelectable(row: $0) }) else { return }

    outline.selectRowIndexes([first], byExtendingSelection: false)
  }

  @objc private func pickScope(_ sender: NSSegmentedControl) { run?.scope = SearchRun.Scope(rawValue: sender.selectedSegment) ?? .project }

  @objc private func clickRow(_ sender: Any?) { open(row: outline.clickedRow) }

  /// A turn opens itself; a conversation opens its newest matching turn.
  private func open(row: Int) {
    guard row >= 0, let item = outline.item(atRow: row) as? Item else { return }

    switch item.kind {
    case .header: break
    case .result(let group): run?.open(group.target)
    case .turn(let hit): run?.open(hit.target)
    }
  }

  /// A short date that leaves the narrow sidebar room for titles: "3w ago".
  private static func date(_ date: Date) -> String { date.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)) }

  // MARK: Outline

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { (item as? Item)?.children.count ?? items.count }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { (item as? Item)?.children[index] ?? items[index] }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { !((item as? Item)?.children.isEmpty ?? true) }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
    if case .header = (item as? Item)?.kind { true } else { false }
  }

  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { !self.outlineView(outlineView, isGroupItem: item) }

  /// Option-clicking a conversation's triangle opens or closes every conversation, as Xcode's Find navigator does.
  func outlineViewItemDidExpand(_ notification: Notification) { toggleAll(expand: true, notification) }

  func outlineViewItemDidCollapse(_ notification: Notification) { toggleAll(expand: false, notification) }

  private func toggleAll(expand: Bool, _ notification: Notification) {
    guard !isTogglingAll, NSEvent.modifierFlags.contains(.option), let toggled = notification.userInfo?["NSObject"] as? Item, case .result = toggled.kind else { return }

    isTogglingAll = true
    let results = items.flatMap { item in if case .header = item.kind { item.children } else { [item] } }

    for result in results where !result.children.isEmpty {
      if expand { outline.expandItem(result) } else { outline.collapseItem(result) }
    }

    isTogglingAll = false
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let item = item as? Item, let run else { return nil }

    if case .header(let title) = item.kind {
      let cell = outlineView.makeView(withIdentifier: SidebarHeaderCell.identifier, owner: nil) as? SidebarHeaderCell ?? SidebarHeaderCell()
      cell.textField?.stringValue = title
      return cell
    }

    let identifier = NSUserInterfaceItemIdentifier("searchListRow")
    let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? SearchResultCell ?? SearchResultCell(identifier)
    let size = NSFont.systemFontSize

    switch item.kind {
    case .header: break
    case .result(let group):
      let title = group.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? group.title
      let count = group.turns.count > 1 ? String(localized: .searchTurns(count: group.turns.count)) : nil
      let detail = [count, group.date.map(Self.date)].compactMap { $0 }.joined(separator: " \u{B7} ")
      cell.show(icon: SearchRun.icon(of: group.target), title: NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.labelColor]), detail: detail)
    case .turn(let hit):
      if texts[hit.target] == nil { want(hit.target) }

      let snippet = texts[hit.target].map { SearchResults.snippet($0, title: hit.title, words: run.words).text } ?? ""
      cell.show(icon: nil, title: run.emphasized(snippet, size: NSFont.smallSystemFontSize, color: .secondaryLabelColor), detail: hit.date.map(Self.date) ?? "")
    }

    return cell
  }

  /// Fetches the text of turns that came on screen, together once the outline has drawn them.
  private func want(_ target: SearchTarget) {
    wanted.insert(target)
    guard fetching == nil else { return }

    fetching = Task { [weak self] in
      await Task.yield()

      // Turns that come on screen during a fetch go in the next one.
      while let self, !Task.isCancelled, !wanted.isEmpty {
        let targets = wanted
        var found: [SearchTarget: String] = [:]
        wanted = []

        do {
          found = try await SearchSpotlight.texts(of: Array(targets))
        } catch is CancellationError {
          return
        } catch {
          log.error("Search snippets failed: \(error.localizedDescription, privacy: .public)")
        }

        guard !Task.isCancelled else { return }

        // A turn whose text could not be fetched keeps empty text, so its row does not ask again on every draw.
        for target in targets { texts[target] = found[target] ?? "" }

        let rows = IndexSet((0..<outline.numberOfRows).filter { row in
          guard case .turn(let hit) = (outline.item(atRow: row) as? Item)?.kind else { return false }

          return targets.contains(hit.target)
        })
        outline.reloadData(forRowIndexes: rows, columnIndexes: [0])
      }

      guard !Task.isCancelled else { return }

      self?.fetching = nil
    }
  }
}

/// Return opens the selected row.
final class SearchOutlineView: NSOutlineView {
  var onReturn: () -> Void = {}

  func isSelectable(row: Int) -> Bool { delegate?.outlineView?(self, shouldSelectItem: item(atRow: row) as Any) ?? true }

  override func keyDown(with event: NSEvent) {
    // Return and Enter.
    if event.keyCode == 36 || event.keyCode == 76 { return onReturn() }

    super.keyDown(with: event)
  }
}
