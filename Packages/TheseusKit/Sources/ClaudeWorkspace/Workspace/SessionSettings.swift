import ClaudeEngine

/// What was picked for a session. A nil field leaves the CLI's default in force.
public struct SessionSettings: Codable, Sendable, Hashable {
  /// A `value` from `InitializeInfo.models`, such as `opus`.
  public var model: String?
  /// low, medium, high, xhigh or max.
  public var effort: String?
  public var permissionMode: PermissionMode?
  public var fastMode: Bool?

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
    let reply = transcript.messages.last { message in
      guard case .assistant(let reply) = message.kind else { return false }

      return reply.parentToolUseId == nil && reply.message.model != "<synthetic>"
    }
    guard let reply, case .assistant(let body) = reply.kind else { return }

    let id = reply.raw["requestedModel"]?.string ?? body.message.model
    model = models.model(restoring: id)?.value ?? id
    effort = reply.raw["effort"]?.string ?? fallback.effort
    fastMode = reply.raw["message"]?["usage"]?["speed"]?.string.map { $0 == "fast" } ?? fallback.fastMode
  }
}
