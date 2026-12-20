import AppKit
import ClaudeWorkspace
import TheseusCore

extension AppDelegate {
  /// A row's or tile's button: picks the option of the one question the session waits on, or sends the choice as the reply to its
  /// `wrap_up` question, opening its process first, as the transcript card's buttons do.
  func answer(_ session: Session, with choice: String, in window: NSWindow?) {
    guard let question = session.rowQuestion, question.choices.contains(choice) else { return }

    if let requestId = question.requestId {
      guard let request = session.live?.pendingPermissions.first(where: { $0.requestId == requestId }) else { return }

      return session.answerQuestion(request, choice)
    }

    Task {
      do {
        let live = try await workspace.open(session, configure: GeneralSettings.configureLaunch) { [weak window] folder in try await ProjectTrust.confirm(folder, in: window) }
        // Something sent meanwhile, here or in the conversation, already moved past the question.
        guard session.ask != nil else { return }

        try await live.send(choice)
      } catch {
        guard !(error is ProjectTrust.Declined) else { return }

        showError(error, as: String(localized: .conversationSendFailed), on: window)
      }
    }
  }
}
