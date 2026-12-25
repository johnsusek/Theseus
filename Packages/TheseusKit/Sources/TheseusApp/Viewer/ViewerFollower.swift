import ClaudeWorkspace
import ConversationKit
import TheseusCore
import TheseusUI

/// Follows one conversation for its window's Viewer: tells the Viewer when the transcript changed, opens the files a SendUserFile call
/// sends, lets the Viewer's mod tabs follow the conversation on screen, and frees the pages a turn's tools used when it ends.
@MainActor
final class ViewerFollower: ConversationViewer {
  private unowned let conversation: ConversationController
  /// The live page the conversation's tools last used, which they act on when they name no tab while it is off screen.
  weak var page: LivePage?
  /// The transcript revision last taken in, nil until the conversation loads or after it went off screen.
  private var revision: Int?
  private var sessionId: String?
  /// The transcript changed during a turn and the start page has not listed it yet.
  private var homeIsStale = false
  /// The SendUserFile calls already seen, so only one that finishes later opens its files; nil until the session first loads.
  private var sentCalls: Set<String>?

  init(conversation: ConversationController) { self.conversation = conversation }

  private var viewer: Viewer { conversation.viewer }

  var responders: [AnyObject] { [viewer, viewer.artifactCommands] }

  /// The window's Viewer stays as it is for the conversation that comes on screen next, and this one is taken in whole when it returns.
  func suspend() {
    revision = nil
    viewer.takeIn(conversation)
  }

  func finishDriving() { viewer.finishDriving() }

  /// Takes the conversation's state whenever it changes.
  func follow(_ followed: Session, isBusy: Bool) {
    let changedSession = followed.id != sessionId
    let needsUpdate = changedSession || followed.transcriptRevision != revision

    if needsUpdate {
      revision = followed.transcriptRevision
      viewer.transcriptChanged(followed.id)
    }

    if changedSession {
      sessionId = followed.id
      sentCalls = nil
    }

    if conversation.isShown { viewer.modPages.observe(followed) }

    if !isBusy { viewer.finishDriving() }

    if homeIsStale, !isBusy, !needsUpdate {
      homeIsStale = false
      return viewer.refreshHome()
    }

    guard needsUpdate else { return }

    if changedSession { viewer.update() }

    let sends = followed.transcript.toolCalls.filter { $0.kind == .sentFile && $0.status == .completed }
    let fresh = sentCalls.map { seen in sends.filter { !seen.contains($0.id) } } ?? []
    sentCalls = Set(sends.map(\.id))

    for call in fresh {
      for file in SentFileShowing.files(of: call, in: conversation.folder) {
        if case .viewer(let target) = file.showing { viewer.show(target, selecting: conversation.isShown) }
      }
    }

    // Listing the start page rescans the whole transcript, so a turn that streams many messages lists it once, when it ends.
    homeIsStale = isBusy && !changedSession
    if !homeIsStale { viewer.refreshHome() }
  }
}
