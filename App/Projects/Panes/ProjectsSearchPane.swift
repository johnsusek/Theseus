import AppKit
import TheseusCore

/// The Search row's pane: every project's turns whose prompt or replies hold the toolbar field's words, over the selected turn's
/// conversation scrolled to it. Return or a double-click opens the turn in its conversation's window, with the words in its Find bar.
final class ProjectsSearchPane: NSSplitViewController, ProjectsPane {
  private let services: AppServices
  private let matches: SearchMatches
  private let list: SearchMatchList
  private let preview: ConversationPreview

  init(services: AppServices) {
    let matches = SearchMatches()
    self.services = services
    self.matches = matches
    list = SearchMatchList(matches: matches, progress: services.search.progress)
    preview = ConversationPreview(services: services, placeholder: String(localized: .projectsSearchNone))
    super.init(nibName: nil, bundle: nil)
    stack(list.table, over: preview, autosaveName: "ProjectsSearchPreview")
    list.table.onSelect = { [unowned self] in show(list.table.selected) }
    list.onOpen = { [services] hit, query in services.search.open(hit.target, query: query, from: nil) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectsSearchPane is built in code") }

  var badge: Int? { nil }

  var rowTable: RowSelecting { list.table }

  var filterBar: PaneFilterBar? { list.bar }

  var subtitle: String {
    let found = matches.found
    return found.words.isEmpty ? "" : String(localized: .projectsSearchResults(count: found.turns.count))
  }

  func find(_ text: String) { matches.search(text) }

  /// The window closing lets the conversation shown go, and showing it again brings the selected one back.
  override func viewWillAppear() {
    super.viewWillAppear()
    show(list.table.selected)
  }

  override func viewDidDisappear() {
    super.viewDidDisappear()
    preview.show([], rows: 0)
  }

  private func show(_ hit: SearchHit?) {
    guard let hit, case .turn(let id, let turn, _) = hit.target else { return preview.show([], rows: 0) }

    preview.show(services.workspace.session(id).map { [$0] } ?? [], rows: 1, turn: turn)
  }
}
