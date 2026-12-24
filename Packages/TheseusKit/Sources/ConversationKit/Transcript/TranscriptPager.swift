import ClaudeWorkspace
import TheseusCore

/// Which of a conversation's turns the transcript renders: about a dozen at first, the latest or those around a turn the reader
/// jumps to, then more on either side as the reader nears an end of them.
@MainActor
final class TranscriptPager {
  private static let initialTurns = 12
  private static let backfillTurns = 16
  /// Builds the window's elements. Its unloaded turns are those before the window.
  private(set) var builder = TranscriptBuilder()
  /// The turn after the window, nil while the window reaches the latest turn.
  private(set) var lastTurn: Int? {
    didSet { onLaterTurns(lastTurn != nil) }
  }

  /// Whether turns after the window are left out, called whenever the window's end is set.
  var onLaterTurns: (Bool) -> Void = { _ in }

  var hasEarlier: Bool { builder.unloadedTurnCount > 0 }
  var hasLater: Bool { lastTurn != nil }
  var hasMore: Bool { hasEarlier || hasLater }

  /// Turns to another conversation, with the builder it had when it was last shown or a new one.
  func resume(_ builder: TranscriptBuilder) { self.builder = builder }

  /// Turns to another lens's builder, which keeps closed the next-step cards closed until now, and hands back the one shown until
  /// now, its built rows let go, for its lens to come back to.
  func swap(to next: TranscriptBuilder) -> TranscriptBuilder {
    lastTurn = nil
    builder.discardCache()
    let previous = builder
    builder = next
    builder.dismissed = previous.dismissed
    return previous
  }

  /// Lets go of the built rows and the window's end, and returns the window as it was, for the conversation to come back to.
  func suspend() -> (firstTurn: Int, lastTurn: Int?) {
    let window = (builder.unloadedTurnCount, lastTurn)
    lastTurn = nil
    builder.discardCache()
    return window
  }

  /// Ends the window where a suspended conversation's ended, nil for the latest turn.
  func reopen(endingBefore lastTurn: Int?) { self.lastTurn = lastTurn }

  /// Builds every turn again on the next update.
  func discardCache() { builder.discardCache() }

  func toggle(_ id: String) { builder.toggle(id) }

  func setLevel(_ level: TranscriptLevel) {
    if builder.level != level { builder.level = level }
  }

  /// Whether `turn` is in the conversation but outside the window.
  func leavesOut(_ turn: Int, in transcript: Transcript) -> Bool {
    guard let index = transcript.turns.firstIndex(where: { $0.id == turn }) else { return false }

    return index < builder.unloadedTurnCount || index >= (lastTurn ?? transcript.turns.count)
  }

  /// Puts the window around `turn`, a third of it before, or over the latest turns when `turn` is nil. Returns its first turn.
  func moveWindow(around turn: Int?, in transcript: Transcript) -> Int {
    let turns = transcript.turns

    if let turn, let index = turns.firstIndex(where: { $0.id == turn }) {
      let older = (0..<index).reversed().prefix(Self.initialTurns / 3)
      let newer = (index..<turns.count).prefix(Self.initialTurns - older.count)
      let candidates = Array(newer) + older
      let count = TranscriptRenderWindow.batchCount(in: transcript, indices: candidates, limit: Self.initialTurns)
      let end = index + min(count, newer.count)
      lastTurn = end < turns.count ? end : nil
      return index - max(0, count - newer.count)
    }

    lastTurn = nil
    return turns.count - TranscriptRenderWindow.batchCount(in: transcript, indices: turns.indices.reversed(), limit: Self.initialTurns)
  }

  /// The elements of the turns just before the window, which now starts with them.
  func earlierElements(for input: TranscriptInput) -> [TranscriptElement] {
    let count = TranscriptRenderWindow.batchCount(in: input.transcript, indices: (0..<builder.unloadedTurnCount).reversed(), limit: Self.backfillTurns)
    return builder.earlierElements(count, for: input)
  }

  /// Moves the window's end past the next turns and returns where it ends now, nil when it already reaches the latest turn.
  func extendLater(in transcript: Transcript) -> Int? {
    guard let lastTurn else { return nil }

    let total = transcript.turns.count
    let count = TranscriptRenderWindow.batchCount(in: transcript, indices: min(lastTurn, total)..<total, limit: Self.backfillTurns)
    let end = lastTurn + count
    self.lastTurn = end < total ? end : nil
    return end
  }

  /// The elements an update writes and the index of the first: those up to `end` after the window's end moved there, only the
  /// streaming reply, or the whole window from `firstTurn`.
  func elements(for input: TranscriptInput, streamingOnly: Bool, startingAt firstTurn: Int?, extendingThrough end: Int?) -> (start: Int, elements: [TranscriptElement]) {
    if let lastTurn, lastTurn >= input.transcript.turns.count { self.lastTurn = nil }

    let appended = end.flatMap { builder.laterElements(for: input, endingBefore: $0) }
    return appended ?? (streamingOnly ? builder.streamingElements(for: input) : nil) ?? (0, builder.elements(for: input, startingAt: firstTurn ?? builder.unloadedTurnCount, endingBefore: lastTurn))
  }
}
