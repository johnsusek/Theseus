import ClaudeWorkspace
import Observation

/// How many of some sessions show each status mark, and how many need attention.
public struct AttentionCounts: Equatable {
  /// Sessions per mark; a mark no session shows is left out.
  public private(set) var marks: [StatusMark: Int] = [:]
  /// Sessions waiting on you or holding a reply not yet read, whatever mark they show, as `SessionState.needsAttention` reads them.
  public private(set) var needingAttention = 0

  /// Counts `sessions` as they stand now.
  @MainActor
  public init(_ sessions: [Session]) {
    for session in sessions {
      let state = session.state

      if let mark = StatusMark(state) { marks[mark, default: 0] += 1 }

      if state.needsAttention { needingAttention += 1 }
    }
  }

  /// The sessions that show `mark`, zero when none does.
  public subscript(mark: StatusMark) -> Int { marks[mark] ?? 0 }
}

/// The sessions `sessions` picks and their `AttentionCounts`, kept current as either changes. `sessions` runs again whenever a value
/// it read changes, so it filters what it reads, such as every project's sessions or the ones the windows list.
@MainActor @Observable
public final class AttentionSummary {
  /// The sessions the closure picked last.
  public private(set) var sessions: [Session] = []
  /// The counts of those sessions.
  public private(set) var counts = AttentionCounts([])

  /// Starts tracking what `sessions` returns.
  public init(_ sessions: @escaping @MainActor () -> [Session]) {
    keepCurrent(self) { summary in
      let picked = sessions()
      let counts = AttentionCounts(picked)

      if !summary.sessions.elementsEqual(picked, by: ===) { summary.sessions = picked }

      if summary.counts != counts { summary.counts = counts }
    }
  }
}
