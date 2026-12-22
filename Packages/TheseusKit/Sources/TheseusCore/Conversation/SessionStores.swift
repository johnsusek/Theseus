import ClaudeWorkspace
import Foundation

/// What the app keeps for each session beside its record, in files in `directory`: its Viewer tabs, its draft and the paths its
/// prompts named, and in defaults the artifacts it last showed. It hands itself to the workspace, which forgets a session's record and
/// all of these together.
@MainActor
public final class SessionStores: SessionStateStore {
  public let viewer: ViewerStore
  public let drafts: Drafts
  public let attachedPaths: AttachedPaths
  public let shownArtifacts: ShownArtifacts

  public init(directory: URL, workspace: Workspace, shownArtifacts: ShownArtifacts = ShownArtifacts()) {
    viewer = ViewerStore(directory: directory)
    drafts = Drafts(directory: directory)
    attachedPaths = AttachedPaths(directory: directory)
    self.shownArtifacts = shownArtifacts
    workspace.sessionStores = self
  }

  public var sessionIds: Set<String> { viewer.sessionIds.union(drafts.sessionIds).union(attachedPaths.sessionIds).union(shownArtifacts.sessionIds) }

  public func forget(_ sessions: Set<String>) {
    viewer.forget(sessions)
    drafts.forget(sessions)
    attachedPaths.forget(sessions)
    shownArtifacts.forget(sessions: sessions)
  }

  public func forked(_ source: String, as fork: String) { attachedPaths.copy(from: source, to: fork) }

  /// Writes the tabs and drafts waiting to be saved, as the app quits.
  public func flush() async {
    await viewer.flush()
    await drafts.flush()
  }
}
