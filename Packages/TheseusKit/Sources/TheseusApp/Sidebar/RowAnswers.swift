import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// A pick for a row's question: an option of the request `requestId` names, or the reply to a `wrap_up` question while that is nil.
struct RowAnswer {
  let session: Session
  let requestId: String?
  let choice: String
}

extension AppServices {
  /// A row's, tile's or history row's answer, sent up the responder chain by a pull-down whose picked item holds the `RowAnswer`, or a
  /// button whose cell does. It picks the request's option, or sends the choice as the reply to the `wrap_up` question, opening the
  /// session's process first, as the transcript card's buttons do.
  public func answer(_ sender: NSControl) {
    let held = (sender as? NSPopUpButton)?.selectedItem?.representedObject ?? sender.cell?.representedObject
    guard let picked = held as? RowAnswer else { return }

    let session = picked.session

    if let requestId = picked.requestId {
      guard let request = session.live?.pendingPermissions.first(where: { $0.requestId == requestId }) else { return }

      return session.answerQuestion(request, picked.choice)
    }

    guard let question = session.rowQuestion, question.requestId == nil, question.choices.contains(picked.choice) else { return }

    let window = sender.window

    Task {
      do {
        let live = try await workspace.open(session, configure: GeneralSettings.configureLaunch) { [weak window] folder in try await ProjectTrust.confirm(folder, in: window) }
        // Something sent meanwhile, here or in the conversation, already moved past the question.
        guard session.ask != nil else { return }

        try await live.send(picked.choice)
      } catch {
        guard !(error is ProjectTrust.Declined) else { return }

        showError(error, as: String(localized: .conversationSendFailed), on: window)
      }
    }
  }
}
