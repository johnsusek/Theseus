import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// What shows under the Search results for the selected thing, as its own section shows it: a conversation's transcript, at the turn
/// for a message and the latest run's for a trigger, a library item's page, a server's or task's output or a configuration item's file.
/// A bookmark shows nothing.
final class SearchDetail: NSViewController {
  private let services: AppServices
  private let conversation: ConversationPreview
  private let preview: LibraryPreview
  private let server = ServerOutput()
  private let config = ConfigDetail()

  init(services: AppServices) {
    self.services = services
    conversation = ConversationPreview(services: services, placeholder: String(localized: .projectsSearchNone))
    preview = LibraryPreview(services: services)
    super.init(nibName: nil, bundle: nil)
    preview.onOpen = { [services] in services.open($0) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SearchDetail is built in code") }

  override func loadView() {
    view = NSView()

    for child in [conversation, preview, server, config] as [NSViewController] { embed(child) }

    show(nil)
  }

  /// Shows `item`'s detail, and lets go of every other, as of a conversation no longer shown.
  func show(_ item: SearchItem?) {
    loadViewIfNeeded()
    var sessions: [Session] = []
    var turn: Int?
    var listed: ListedLibraryItem?
    var shown: ProjectsServer?
    var row: ConfigRow?

    switch item {
    case .conversation(let session):
      sessions = [session]
    case .message(let hit):
      if case .turn(let id, let at, _) = hit.target, let session = services.workspace.session(id) {
        sessions = [session]
        turn = at
      }
    case .trigger(let trigger):
      sessions = trigger.latestSession.flatMap(services.workspace.session).map { [$0] } ?? []
    case .libraryItem(let found, _):
      listed = found
    case .server(let found):
      shown = found
    case .config(_, let found):
      row = found
    case .bookmark, nil:
      break
    }

    // A selected thing with no conversation leaves the pane blank rather than saying nothing is selected.
    conversation.show(sessions, rows: item == nil ? 0 : 1, turn: turn)
    preview.show(listed)
    server.show(shown)
    config.show(row)
    preview.view.isHidden = listed == nil
    server.view.isHidden = shown == nil
    config.view.isHidden = row == nil
    conversation.view.isHidden = listed != nil || shown != nil || row != nil
  }
}
