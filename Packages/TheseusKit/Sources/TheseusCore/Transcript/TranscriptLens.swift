import ClaudeEngine
import ClaudeWorkspace

/// What of each turn a transcript shows: the whole conversation, or only one kind of thing its turns did.
public enum TranscriptLens: String, CaseIterable, Sendable {
  /// Every prompt, reply, call and card.
  case transcript
  /// Edits as their diffs.
  case diffs
  /// Images the turns' calls returned, and those attached to prompts or sent.
  case images
  /// Commands as typed, without their output.
  case commands
  /// Files attached to prompts, sent, shown or linked, and pages opened.
  case files
}

extension TranscriptLens {
  /// The lenses with something to show in `transcript`, read from its calls and prompts. Files linked only from replies are not counted.
  public static func filled(in transcript: Transcript) -> Set<TranscriptLens> {
    var lenses: Set<TranscriptLens> = [.transcript]

    for call in transcript.toolCalls {
      let isDone = call.result != nil && call.status == .completed

      switch call.kind {
      case .shell, .terminal: lenses.insert(.commands)
      case .file(.edit), .file(.write): if isDone { lenses.insert(.diffs) }
      case .sentFile, .page, .shownFile: if isDone { lenses.insert(.files) }
      default: break
      }

      if isDone, call.result?.contains(where: \.isImage) == true { lenses.insert(.images) }
    }

    for turn in transcript.turns {
      if turn.promptKind?.shell?.command != nil { lenses.insert(.commands) }
      if turn.prompt?.contains(where: \.isImage) == true { lenses.insert(.images) }
    }

    return lenses
  }
}

private extension ContentBlock {
  var isImage: Bool {
    guard case .image = self else { return false }

    return true
  }
}
