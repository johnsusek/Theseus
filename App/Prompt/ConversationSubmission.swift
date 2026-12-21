import AppKit
import ClaudeEngine
import ClaudeWorkspace
import TheseusCore

extension ConversationController {
  /// Sends the draft, waiting for the process if it is still starting and resuming the session if its process has exited.
  /// The CLI queues a prompt sent mid-turn.
  /// A reply typed while Claude waits on a question answers it in the user's own words, rather than queueing behind it.
  func send() {
    // A custom model's code typed while the process started switches to it now, or, while the process still starts, waits in the draft.
    let left = takeShortcode(sending: true)
    guard left?.shortcode.customModel == nil else { return NSSound.beep() }

    let draft = content.prompt.draft
    let attachments = content.prompt.attachments
    let custom = session?.customModel
    // A custom-model conversation has no Claude models for a shortcode to pick.
    let match = custom == nil ? left : nil
    let code = match?.shortcode.keeping(conversation.appliedPicks.settings.effort, among: conversation.models)
    let text = String(draft.dropFirst(match?.length ?? 0)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || !attachments.isEmpty else { return }

    if let custom, attachments.contains(where: { $0.imageData != nil }) {
      do {
        guard try services.workspace.modelServers.takesImages(custom) else { return report(ImagesRefused(model: custom.modelId), as: String(localized: .conversationSendFailed)) }
      } catch {
        return report(error, as: String(localized: .conversationSendFailed))
      }
    }

    content.prompt.draft = ""
    content.prompt.attachments = []

    // An edited prompt goes back to before the turn that asks, so it is no answer to the question.
    if edit == nil, attachments.isEmpty, let session, let question = session.live?.pendingPermissions.first(where: { RequestKind($0) == .question }) {
      if let code { pick(code) }

      content.transcript.followBottom()
      return session.answer(question, with: text)
    }

    send(text, attachments: attachments, applying: code)
  }

  /// A shortcode from the start of the draft applies before the text goes out. If it fails, nothing is sent and the draft gets its code back.
  /// An edited prompt first takes the conversation back to where it was sent from, which ends whatever the session is running.
  func send(_ text: String, attachments: [PromptAttachment] = [], applying code: Shortcode? = nil) {
    let (prompt, edited) = conversation.queue(text, attachments: attachments)
    content.transcript.followBottom()
    refresh()

    let starting = prepareSessionForSend()
    let steps = SendSteps(authorize: { [self] directory in
      guard FileManager.default.fileExists(atPath: directory.path) else { throw FolderMissing(path: directory.path) }

      try await confirmProjectTrust(directory)
    }, rewound: { [self] prompts in
      refresh()

      if case .appPanel = host.style { try await services.appHistory.restore(host.project, before: prompts) }
    }, importAttachments: importedIntoApp, returned: { [self] prompt, prefix, failure in
      restore(prompt, prefix: prefix)

      switch failure {
      case .shortcode(let error):
        report(error, as: String(localized: .shortcodeApplyFailed))
      case .send(let error):
        guard !(error is ProjectTrust.Declined) else { return }

        report(error, as: String(localized: .conversationSendFailed))
      case nil:
        break
      }
    })
    conversation.deliver(prompt, editing: edited, applying: code, after: starting, steps: steps)
  }

  /// An app's session reads only the app's folder, so in its panel each attached file is imported into the app first and the prompt
  /// names the copy, and an image its preview too. Pasted images and text go as they are.
  private func importedIntoApp(_ attachments: [PromptAttachment]) async throws -> [PromptAttachment] {
    guard case .appPanel = host.style else { return attachments }

    var imported: [PromptAttachment] = []

    for attachment in attachments {
      guard let url = attachment.url else {
        imported.append(attachment)
        continue
      }

      let copy = try await services.extensionLoader.importAttachment(at: url, into: folder)
      let file = folder.appending(path: copy.path)

      imported.append(PromptAttachment(pathOf: file))

      if copy.isImage { imported.append(PromptAttachment(pathOf: folder.appending(path: AppAttachments.previewPath(of: copy.path)))) }
    }

    return imported
  }

  /// Takes the prompts queued behind the running turn back into the draft, once each is out of the CLI's queue. One the turn has
  /// already taken in stays where it is.
  func editQueued() {
    conversation.editQueued(returned: { [self] prompt in restore(prompt) }, failed: { [self] error in report(error, as: String(localized: .conversationEditQueuedFailed)) })
  }

  /// Puts a prompt that was not sent back in the field, after anything typed since.
  private func restore(_ prompt: SentPrompt, prefix: String = "") {
    let draft = content.prompt.draft
    content.prompt.draft = draft.isEmpty ? prefix + prompt.text : prefix + draft + "\n" + prompt.text
    content.prompt.attachments = prompt.attachments + content.prompt.attachments
    refresh()
  }
}

/// A conversation's folder that was moved or deleted, which the CLI cannot start in.
private struct FolderMissing: LocalizedError {
  let path: String
  var errorDescription: String? { String(localized: .conversationFolderMissing(path: (path as NSString).abbreviatingWithTildeInPath)) }
}

/// An image attached for a custom model whose server reports it reads only text.
private struct ImagesRefused: LocalizedError {
  let model: String
  var errorDescription: String? { String(localized: .conversationImagesRefused(model: model)) }
}
