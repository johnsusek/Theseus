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
    takeShortcode()
    guard !draftPicksCustomModel else { return NSSound.beep() }

    let draft = content.prompt.draft
    let attachments = content.prompt.attachments
    let custom = session?.customModel
    // A custom-model conversation has no Claude models for a shortcode to pick.
    let match = custom == nil ? Shortcode.prefix(of: draft, among: models, keeping: appliedPicks.settings.effort) : nil
    let code = match?.shortcode
    let text = String(draft.dropFirst(match?.length ?? 0)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || !attachments.isEmpty else { return }

    if let custom, attachments.contains(where: { $0.imageData != nil }) {
      do {
        guard try app.workspace.modelServers.takesImages(custom) else { return report(ImagesRefused(model: custom.modelId), as: String(localized: .conversationSendFailed)) }
      } catch {
        return report(error, as: String(localized: .conversationSendFailed))
      }
    }

    content.prompt.draft = ""
    content.prompt.attachments = []

    if attachments.isEmpty, let live = session?.live, let question = live.pendingPermissions.first(where: { RequestKind($0) == .question }) {
      let questions = question.questions
      let decision: PermissionDecision = questions.count == 1 ? .answer([questions[0].question: text], to: question) : .deny(message: ownWordsPrefix + text)
      if let code { pick(code) }

      content.transcript.followBottom()
      return live.respond(to: question, with: decision)
    }

    send(text, attachments: attachments, applying: code)
  }

  /// A shortcode from the start of the draft applies before the text goes out. If it fails, nothing is sent and the draft gets its code back.
  func send(_ text: String, attachments: [PromptAttachment] = [], applying code: Shortcode? = nil) {
    let prompt = SentPrompt(uuid: UUID().uuidString.lowercased(), text: text, attachments: attachments)
    sent.append(prompt)
    content.transcript.followBottom()
    refresh()

    let starting = prepareSessionForSend()
    sending = Task { [previous = sending] in
      await previous?.value

      do {
        guard let starting else { return restore(prompt) }

        let session: Session

        // A failed start has already put up its own alert.
        do {
          session = try await starting.value
        } catch {
          return restore(prompt)
        }

        let live = try await app.workspace.open(session, configure: GeneralSettings.configureLaunch, authorize: { directory in
          guard FileManager.default.fileExists(atPath: directory.path) else { throw FolderMissing(path: directory.path) }

          try await self.confirmProjectTrust(directory)
        })

        if let code {
          do {
            try await live.apply(code)
            SessionSettings.lastChosen.model = code.model
            SessionSettings.lastChosen.effort = code.effort
          } catch {
            restore(prompt, prefix: code.code + ": ")
            return report(error, as: String(localized: .shortcodeApplyFailed))
          }
        }

        // Recorded ahead of the send, so the echo finds its files.
        app.attachedPaths.record(PromptAttachment.paths(of: attachments, base: folder), for: prompt.uuid)
        try await live.send(PromptAttachment.blocks(text: text, attachments: attachments, base: folder), uuid: prompt.uuid)
        hasSent = true
      } catch {
        restore(prompt)
        guard !(error is ProjectTrust.Declined) else { return }

        report(error, as: String(localized: .conversationSendFailed))
      }
    }
  }

  /// Takes the prompts queued behind the running turn back into the draft, once each is out of the CLI's queue. One the turn has
  /// already taken in stays where it is.
  func editQueued() {
    guard let live = session?.live else { return }

    let queued = sent
    Task { [sending] in
      await sending?.value

      do {
        for prompt in queued where try await live.cancelQueued(prompt.uuid) { restore(prompt) }
      } catch {
        report(error, as: String(localized: .conversationEditQueuedFailed))
      }
    }
  }

  /// Puts a prompt that was not sent back in the field, after anything typed since, and forgets the paths it was to go out with.
  private func restore(_ prompt: SentPrompt, prefix: String = "") {
    let draft = content.prompt.draft
    sent.removeAll { $0 == prompt }
    app.attachedPaths.record([], for: prompt.uuid)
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
