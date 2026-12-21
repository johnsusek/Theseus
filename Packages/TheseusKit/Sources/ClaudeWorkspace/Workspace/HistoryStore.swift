import ClaudeEngine
import Foundation

/// Which sessions hold their decoded history: read from disk on first use, kept while on screen or running, and dropped once hidden,
/// with one recently hidden history kept for quick switches between conversations.
@MainActor
final class HistoryStore {
  private let index: SessionIndex
  private var deferred: (session: Session, release: Task<Void, Never>)?

  init(index: SessionIndex) {
    self.index = index
  }

  /// Reads the session's transcript from disk the first time it is called. A caller that comes while the read is in flight waits for
  /// it, so a later read never replaces turns added since.
  func load(_ session: Session) async throws {
    if let pending = session.historyLoad { return try await pending.value }

    // A subagent's transcript is its part of its parent's, which keeps it current from then on.
    if session.agent != nil, let parent = session.parent {
      try await load(parent)
      guard session.historyLoad == nil else { return }

      session.historyLoad = Task {}
      session.unloadedHistory = nil
      parent.refreshAgentHistory(session)
      return
    }

    guard let file = session.transcriptFile else { return }

    try await read(session, from: file).value
  }

  /// Reads a transcript for a single request without keeping it.
  func snapshot(_ session: Session) async throws -> Transcript {
    if let pending = session.historyLoad {
      do {
        try await pending.value
      } catch is CancellationError where !Task.isCancelled {
        // The conversation may have released its history while this request was waiting.
      }

      if session.historyLoad != nil { return session.transcript }
    }

    if let agent = session.agent, let parent = session.parent {
      let transcript = try await snapshot(parent)
      return transcript.agentFrames(agent.toolUseId).map(transcript.agentTranscript) ?? Transcript()
    }

    if session.live?.isRunning == true { return session.transcript }
    guard let file = session.transcriptFile else { return session.transcript }

    let (transcript, _) = try await Self.readHistory(TranscriptHistoryReader(), file, branch: session.branch, leavesLastTurnOpen: session.owner?.isBusy == true, keepsAgentsActive: session.owner != nil)
    return transcript ?? Transcript()
  }

  func release(_ session: Session) async {
    guard !Task.isCancelled else { return }

    cancelDeferredRelease(of: session)
    session.releasesHistory = true
    await releaseHidden(session)
  }

  func deferRelease(_ session: Session) {
    session.releasesHistory = true
    guard session.live?.isRunning != true, !session.transcript.turns.isEmpty else {
      Task { await releaseHidden(session) }
      return
    }

    if let previous = deferred {
      guard previous.session !== session else { return }

      previous.release.cancel()
      Task { await releaseHidden(previous.session) }
    }

    deferred = (session, Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(10))
      } catch {
        return
      }

      guard let self, !Task.isCancelled else { return }

      deferred = nil
      await releaseHidden(session)
    })
  }

  func retain(_ session: Session) {
    cancelDeferredRelease(of: session)
    session.releasesHistory = false
  }

  private func cancelDeferredRelease(of session: Session) {
    guard deferred?.session === session else { return }

    deferred?.release.cancel()
    deferred = nil
  }

  /// Drops the history of a session marked to release it, once nothing keeps it: no process, no launch, and no subagent on screen.
  func releaseHidden(_ session: Session) async {
    // A subagent on screen reads its parent's transcript.
    guard session.releasesHistory, deferred?.session !== session, session.live?.isRunning != true, session.opening == nil, !session.children.contains(where: { $0.agent != nil && $0.historyLoad != nil }) else { return }

    if session.transcriptFile == nil, !session.transcript.turns.isEmpty,
       let summary = await index.summaries(of: [session.id]).first,
       !Task.isCancelled, session.releasesHistory, session.live?.isRunning != true, session.opening == nil {
      index.apply(summary)
    }

    guard !Task.isCancelled, session.releasesHistory, deferred?.session !== session, session.transcriptFile != nil, session.live?.isRunning != true, session.opening == nil else { return }

    session.historyLoad?.cancel()
    session.historyLoad = nil
    session.historyReader = nil
    session.historyGeneration += 1
    session.agentHistoryRevisions = []

    if !session.transcript.turns.isEmpty {
      session.unloadedHistory = (session.firstPrompt, session.lastTurnStatus, session.lastTurnStartedAt)
    }

    session.transcript = Transcript()

    if session.agent != nil, let parent = session.parent { await releaseHidden(parent) }
  }

  /// Reads the transcript into the session, leaving its last turn open while another process is busy with it.
  func read(_ session: Session, from file: URL) -> Task<Void, any Error> {
    let isOpen = session.owner?.isBusy == true
    let isOwned = session.owner != nil
    let generation = session.historyGeneration
    let reader = session.historyReader ?? TranscriptHistoryReader()
    let previous = session.historyLoad
    let branch = session.branch
    let load = Task {
      do {
        let (transcript, reader) = try await Self.readHistory(reader, file, branch: branch, leavesLastTurnOpen: isOpen, keepsAgentsActive: isOwned)
        guard !Task.isCancelled, session.historyGeneration == generation else { return }

        session.historyReader = reader

        if let transcript {
          session.unloadedHistory = nil
          session.transcript = transcript
        }
      } catch {
        if session.historyGeneration == generation { session.historyLoad = previous }
        throw error
      }
    }

    session.historyLoad = load
    return load
  }

  /// Reads the transcript from its start again, as after a change of the branch shown.
  func reread(_ session: Session, from file: URL) -> Task<Void, any Error> {
    session.historyGeneration += 1
    session.historyReader = nil
    return read(session, from: file)
  }

  /// Gives the session `transcript` in place of whatever it held, with no read of its own in flight or kept.
  func reset(_ session: Session, to transcript: Transcript) {
    session.historyGeneration += 1
    session.historyReader = nil
    session.historyLoad = Task {}
    session.unloadedHistory = nil
    session.transcript = transcript
  }

  /// Marks a session started here as read, since it has nothing on disk yet.
  func markStarted(_ session: Session) { session.historyLoad = Task {} }

  /// Gives a fork the history it carries from its source.
  func seed(_ session: Session, with transcript: Transcript) { session.transcript = transcript }

  /// Forgets where the last read stopped, once a process of this app writes the history.
  func handOff(_ session: Session) { session.historyReader = nil }

  @concurrent
  private static func readHistory(_ reader: TranscriptHistoryReader, _ file: URL, branch: String?, leavesLastTurnOpen: Bool, keepsAgentsActive: Bool) async throws -> (Transcript?, TranscriptHistoryReader) {
    var reader = reader
    let transcript = try reader.read(file, branch: branch, leavesLastTurnOpen: leavesLastTurnOpen, keepsAgentsActive: keepsAgentsActive)
    return (transcript, reader)
  }

  @concurrent
  static func history(of file: URL, through messageId: String) async throws -> Transcript { try TranscriptHistoryReader.read(file, through: messageId) }

  @concurrent
  static func latestHistory(of file: URL) async throws -> Transcript {
    var reader = TranscriptHistoryReader()
    return try reader.read(file, leavesLastTurnOpen: false, keepsAgentsActive: false) ?? Transcript()
  }
}
