import ClaudeEngine

/// A switch the CLI made to another model on its own, such as after the picked model's safeguards refused a reply.
public struct ModelFallback: Equatable {
  /// The turn item of the CLI's notice.
  public var itemId: String
  /// The id of the model the session ran on before, such as `claude-fable-5-2`.
  public var original: String
  /// The CLI's words on why it switched.
  public var reason: String
}

extension Session {
  /// The CLI's last switch to another model, while the running session is still on that model and nobody picked it.
  public var modelFallback: ModelFallback? {
    guard let live, live.isRunning, let model = live.applied.model else { return nil }

    let picked = live.initializeInfo?.models.model(value: settings.model)?.resolvedID ?? settings.model
    guard picked != model else { return nil }

    for turn in transcript.turns.reversed() {
      for item in turn.items.reversed() {
        // A subagent's switch leaves the session's model as it was.
        guard case .notice(let type, let line) = item.content, Transcript.modelFallbackTypes.contains(type), line["scope"]?.string != "local" else { continue }

        // The transcript file spells the fields in camel case, the stream in snake case.
        guard (line["fallbackModel"] ?? line["fallback_model"])?.string == model, let original = (line["originalModel"] ?? line["original_model"])?.string else { return nil }

        return ModelFallback(itemId: item.id, original: original, reason: line["content"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
      }
    }

    return nil
  }
}
