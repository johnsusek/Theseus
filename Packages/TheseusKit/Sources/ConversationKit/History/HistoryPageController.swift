import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore

/// Conversation > Show All History's page over a conversation: every session of every project, kept current while it shows, and
/// the requests its rows answer.
@MainActor @Observable
final class HistoryPageController: NSObject, RowRequestActions {
  /// Whether the page covers the conversation.
  var isShown = false {
    didSet { showPage(isShown) }
  }
  @ObservationIgnored let page: HistoryPage
  @ObservationIgnored private let sessions: @MainActor () -> [Session]
  @ObservationIgnored private let showPage: @MainActor (Bool) -> Void
  @ObservationIgnored private let showConversation: @MainActor (Session) -> Void
  /// Counts the times the history started watching the workspace, so only the newest pass runs.
  @ObservationIgnored private var watches = 0
  /// The same for the history's cells, restarted after each `show`.
  @ObservationIgnored private var cellWatches = 0

  /// `showPage` puts the page over the conversation or takes it away.
  init(page: HistoryPage, sessions: @escaping @MainActor () -> [Session], showPage: @escaping @MainActor (Bool) -> Void, showConversation: @escaping @MainActor (Session) -> Void) {
    self.page = page
    self.sessions = sessions
    self.showPage = showPage
    self.showConversation = showConversation
    super.init()

    page.history.onOpen = { [unowned self] picked in
      isShown = false
      showConversation(picked)
    }
  }

  /// Keeps the history current while it shows. A pass that finds it hidden reads nothing, which ends the loop. The rows follow only
  /// what decides which sessions list and in what order; the cells on screen follow their own values, so a streaming session
  /// refreshes its row without filtering and sorting every session again.
  func watch() {
    watches += 1
    keepCurrent(self) { [generation = watches] controller in
      guard controller.watches == generation, controller.isShown else { return }

      let history = controller.page.history
      // Subagents list only under their session in the sidebar.
      let sessions = controller.sessions().filter { $0.agent == nil }
      let grouped = history.days(of: sessions)
      // Outside this observation, so the cells it configures are not observed with the rows.
      Task { @MainActor [weak controller] in
        history.show(sessions, grouped: grouped)
        controller?.watchCells()
      }
    }
  }

  /// Follows the values of the history cells on screen, from the rows the last `show` laid out.
  private func watchCells() {
    cellWatches += 1
    keepCurrent(self) { [generation = cellWatches] controller in
      guard controller.cellWatches == generation, controller.isShown else { return }

      controller.page.history.reconfigureVisible()
    }
  }

  func allowRow(_ sender: NSControl) {
    guard let (session, request) = page.history.request(for: sender) else { return }

    session.answerPermission(request, allow: true)
  }

  func denyRow(_ sender: NSControl) {
    guard let (session, request) = page.history.request(for: sender) else { return }

    session.answerPermission(request, allow: false)
  }

  /// A plan or several questions read in full in their own conversation.
  func reviewRow(_ sender: NSControl) {
    guard let picked = page.history.session(for: sender) else { return }

    showConversation(picked)
  }
}
