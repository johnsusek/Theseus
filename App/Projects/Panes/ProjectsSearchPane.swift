import AppKit
import TheseusCore

/// The Search row's pane: every project's turns whose prompt or replies hold the toolbar field's words, over the selected turn's
/// conversation scrolled to it. Return or a double-click opens the turn in its conversation's window, with the words in its Find bar.
final class ProjectsSearchPane: NSSplitViewController, ProjectsPane {
  unowned let app: AppDelegate
  private let matches: SearchMatches
  private let table: SearchMatchTable
  private let preview: ConversationPreview

  init(app: AppDelegate) {
    let matches = SearchMatches()
    self.app = app
    self.matches = matches
    table = SearchMatchTable(matches: matches, progress: app.search.progress)
    preview = ConversationPreview(app: app, placeholder: String(localized: .projectsSearchNone))
    super.init(nibName: nil, bundle: nil)

    let tableItem = NSSplitViewItem(viewController: table)
    let previewItem = NSSplitViewItem(viewController: preview)
    splitView.isVertical = false
    splitView.dividerStyle = .thin
    tableItem.minimumThickness = 120
    previewItem.minimumThickness = 160
    addSplitViewItem(tableItem)
    addSplitViewItem(previewItem)
    splitView.autosaveName = "ProjectsSearchPreview"
    table.onSelect = { [unowned self] in show($0) }
    table.onOpen = { [unowned app] hit, query in app.search.open(hit.target, query: query, from: nil) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsSearchPane is built in code") }

  var badge: Int? { nil }

  var subtitle: String {
    let found = matches.found
    return found.words.isEmpty ? "" : String(localized: .projectsSearchResults(count: found.turns.count))
  }

  func find(_ text: String) { matches.search(text) }

  /// The window closing lets the conversation shown go, and showing it again brings the selected one back.
  override func viewWillAppear() {
    super.viewWillAppear()
    show(table.selected)
  }

  override func viewDidDisappear() {
    super.viewDidDisappear()
    preview.show([], rows: 0)
  }

  private func show(_ hit: SearchHit?) {
    guard let hit, case .turn(let id, let turn, _) = hit.target else { return preview.show([], rows: 0) }

    preview.show(app.workspace.session(id).map { [$0] } ?? [], rows: 1, turn: turn)
  }
}
