import ClaudeWorkspace

/// What a send hands to the view along the way, in the order the send runs.
public struct SendSteps {
  /// Approves the folder the session opens in.
  public var authorize: Workspace.LaunchAuthorization
  /// After a rewind took the conversation back for an edit, with the ids of the edited prompt and of every later turn's prompt.
  public var rewound: @MainActor (_ prompts: [String]) async throws -> Void
  /// The attachments as the prompt names them.
  public var importAttachments: @MainActor ([PromptAttachment]) async throws -> [PromptAttachment]
  /// A prompt that did not go out, already out of `sent`, for the draft to take back after `prefix`, with what failed if anything did.
  public var returned: @MainActor (_ prompt: SentPrompt, _ prefix: String, _ failure: SendFailure?) -> Void

  /// Makes the steps from one closure per stage.
  public init(authorize: @escaping Workspace.LaunchAuthorization, rewound: @escaping @MainActor ([String]) async throws -> Void, importAttachments: @escaping @MainActor ([PromptAttachment]) async throws -> [PromptAttachment], returned: @escaping @MainActor (SentPrompt, String, SendFailure?) -> Void) {
    self.authorize = authorize
    self.rewound = rewound
    self.importAttachments = importAttachments
    self.returned = returned
  }
}

/// Why a prompt did not go out, when it was not that its process never started.
public enum SendFailure {
  /// The shortcode at the start of the draft did not apply, so the text was not sent.
  case shortcode(any Error)
  /// Starting or resuming the session, or sending the prompt, threw.
  case send(any Error)
}

/// An earlier prompt taken back into the draft to send again from where it was first sent.
public struct PromptEdit {
  /// The turn the prompt opened.
  public let turn: Int
  /// The id of the prompt being edited.
  public let promptId: String
  /// The uuid of the last message before the prompt, where the conversation resumes.
  public let resumeAt: String
  /// What the draft held before the prompt replaced it, which Cancel Edit puts back.
  public let draft: String
  /// The attachments the draft held before the prompt replaced it, which Cancel Edit puts back.
  public let attachments: [PromptAttachment]
}
