import AppKit
import ClaudeWorkspace
import TheseusCore

/// An earlier prompt taken back into the draft to send again from where it was first sent.
struct PromptEdit {
  /// The turn the prompt opened.
  let turn: Int
  let promptId: String
  /// The uuid of the last message before the prompt, where the conversation resumes.
  let resumeAt: String
  /// What the draft held before the prompt replaced it, which Cancel Edit puts back.
  let draft: String
  let attachments: [PromptAttachment]
}

extension ConversationController {
  /// Puts a turn's prompt in the draft and shows the conversation as it was before that turn. Nothing changes for the session until
  /// the draft is sent: a turn or task that is running keeps running, and Cancel Edit shows it all again.
  func beginEdit(of turn: Int, resumingAt messageId: String, prompt: String) {
    guard let promptId = session?.transcript.turns.first(where: { $0.id == turn })?.promptId else { return NSSound.beep() }

    // Edit on another prompt keeps the draft the first edit replaced.
    edit = PromptEdit(turn: turn, promptId: promptId, resumeAt: messageId, draft: edit?.draft ?? content.prompt.draft, attachments: edit?.attachments ?? content.prompt.attachments)
    // The refresh unlocks a prompt that an earlier version had locked.
    refresh()
    content.prompt.draft = prompt
    content.prompt.attachments = []
    window?.makeFirstResponder(content.prompt.textView)
    content.transcript.followBottom()
  }

  /// The prompt bar's Cancel Edit, and Esc in the draft.
  @objc func cancelEdit(_ sender: Any?) {
    guard let edit else { return }

    self.edit = nil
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
        try await app.workspace.showBranch(session, holding: promptId)
      } catch {
        report(error, as: String(localized: .conversationVersionFailed))
      }
    }
  }
}
