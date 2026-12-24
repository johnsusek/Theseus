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
