import AppKit
import ClaudeWorkspace
import TheseusCore

extension ConversationController {
  /// Puts a turn's prompt in the draft and shows the conversation as it was before that turn. Nothing changes for the session until
  /// the draft is sent: a turn or task that is running keeps running, and Cancel Edit shows it all again.
  func beginEdit(of turn: Int, resumingAt messageId: String, prompt: String) {
    guard conversation.beginEdit(of: turn, resumingAt: messageId, draft: content.prompt.draft, attachments: content.prompt.attachments) else { return NSSound.beep() }

    // The refresh unlocks a prompt that an earlier version had locked.
    refresh()
    content.prompt.draft = prompt
    content.prompt.attachments = []
    window?.makeFirstResponder(content.prompt.textView)
    content.transcript.followBottom()
  }

  /// The prompt bar's Cancel Edit, and Esc in the draft.
  @objc func cancelEdit(_ sender: Any?) {
    guard let edit = conversation.cancelEdit() else { return }

    content.prompt.draft = edit.draft
    content.prompt.attachments = edit.attachments
    refresh()
  }

  /// Shows the version of a prompt with the uuid `promptId`, and the turns that followed it.
  func showVersion(_ promptId: String) {
    guard let session, !session.isBusyInConversation, sent.isEmpty, rewinding == nil else { return NSSound.beep() }

    cancelEdit(nil)
    Task {
      do {
        try await services.workspace.showBranch(session, holding: promptId)
      } catch {
        report(error, as: String(localized: .conversationVersionFailed))
      }
    }
  }
}
