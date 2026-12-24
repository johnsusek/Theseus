import ClaudeEngine

/// What was picked for a session, or what its process has in force. A nil pick leaves the CLI's default in force.
public struct SessionSettings: Codable, Sendable, Hashable {
  /// A `value` from `InitializeInfo.models`, such as `opus`; in force, the id it resolves to, such as `claude-opus-5-5`.
  public var model: String?
  /// low, medium, high, xhigh or max.
  public var effort: String?
  public var permissionMode: PermissionMode?
  public var fastMode: Bool?

  /// Makes settings from picks; a nil pick leaves the CLI's default.
  public init(model: String? = nil, effort: String? = nil, permissionMode: PermissionMode? = nil, fastMode: Bool? = nil) {
    self.model = model
    self.effort = effort
    self.permissionMode = permissionMode
    self.fastMode = fastMode
  }

  /// The picks of a transcript's last reply and last turn, as the CLI records them; any it leaves out come from `fallback`. The model
  /// is the listed entry its id resolves to, so it reads by name.
  public init(transcript: Transcript, fallback: SessionSettings, models: [InitializeInfo.Model]) {
    self = fallback
    permissionMode = transcript.turns.last?.permissionMode ?? fallback.permissionMode
    guard let last = transcript.lastReply() else { return }

    let id = last.message.requestedModel ?? last.reply.message.model
    model = models.model(restoring: id)?.value ?? id
    effort = last.message.effort ?? fallback.effort
    fastMode = last.reply.message.usage?.speed.map { $0 == "fast" } ?? fallback.fastMode
  }
}
