import ClaudeWorkspace
import TheseusCore
import TheseusUI

/// Follows a conversation's session for its Viewer: takes in a new session's saved tabs, opens the files a SendUserFile call sends,
/// lists the start page again as the transcript changes, and frees the pages a turn's tools used when it ends.
@MainActor
final class ViewerFollower {
  private unowned let viewer: Viewer
  /// The transcript revision last taken in, nil until the conversation loads or after it went off screen.
  private var revision: Int?
  /// The transcript changed during a turn and the start page has not listed it yet.
  private var homeIsStale = false
  /// The SendUserFile calls already seen, so only one that finishes later opens its files; nil until the session first loads.
  private var sentCalls: Set<String>?

  init(viewer: Viewer) { self.viewer = viewer }

  /// Takes the conversation's state whenever it changes.
  func follow(_ followed: Session, isBusy: Bool) {
    let changedSession = followed.id != viewer.session.id
    let needsUpdate = changedSession || followed.transcriptRevision != revision

    if needsUpdate {
      revision = followed.transcriptRevision
      viewer.session.history.invalidateTranscript()
    }

    if changedSession {
      sentCalls = nil
      viewer.adopt(followed.id)
      viewer.modPages.observe(followed)
    }

    if !isBusy { viewer.finishDriving() }

    if homeIsStale, !isBusy, !needsUpdate {
      homeIsStale = false
      return viewer.refreshHome()
    }

    guard needsUpdate else { return }

    if changedSession || viewer.tabs.ids.contains(where: { $0 != ViewerTabs.homeId && !viewer.session.isPinned($0) && viewer.session.history.place(for: $0) == nil }) { viewer.update() }

    let sends = followed.transcript.toolCalls.filter { $0.kind == .sentFile && $0.status == .completed }
    let fresh = sentCalls.map { seen in sends.filter { !seen.contains($0.id) } } ?? []
    sentCalls = Set(sends.map(\.id))

    for call in fresh {
      for file in SentFileShowing.files(of: call, in: viewer.folder) {
        if case .viewer(let target) = file.showing { viewer.show(target) }
      }
    }

    // Listing the start page rescans the whole transcript, so a turn that streams many messages lists it once, when it ends.
    homeIsStale = isBusy && !changedSession
    if !homeIsStale { viewer.refreshHome() }
  }

  /// Forgets the revision taken in, so the conversation's next state is taken in whole.
  func forgetRevision() { revision = nil }
}
