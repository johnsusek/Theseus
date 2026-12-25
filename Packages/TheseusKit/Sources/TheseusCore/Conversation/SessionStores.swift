import ClaudeWorkspace
import Foundation

/// What the app keeps for each session beside its record, in files in `directory`: its draft and the paths its prompts named, and in
/// defaults the library items it last showed. It hands itself to the workspace, which forgets a session's record and all of these together.
@MainActor
public final class SessionStores: SessionStateStore {
  /// Each session's unsent draft.
  public let drafts: Drafts
  /// The paths each session's sent prompts named.
  public let attachedPaths: AttachedPaths
  /// The library items each session last showed.
  public let shownApplets: ShownApplets

  /// Makes the stores over files in `directory` and registers them with `workspace`.
  public init(directory: URL, workspace: Workspace, shownApplets: ShownApplets = ShownApplets()) {
    drafts = Drafts(directory: directory)
    attachedPaths = AttachedPaths(directory: directory)
    self.shownApplets = shownApplets
    workspace.sessionStores = self
  }

  /// Every session any of the stores holds something for.
  public var sessionIds: Set<String> { drafts.sessionIds.union(attachedPaths.sessionIds).union(shownApplets.sessionIds) }

  /// Drops everything the stores hold for `sessions`.
  public func forget(_ sessions: Set<String>) {
    drafts.forget(sessions)
    attachedPaths.forget(sessions)
    shownApplets.forget(sessions: sessions)
  }

  /// Gives the session `fork` a copy of the paths `source` recorded.
  public func forked(_ source: String, as fork: String) { attachedPaths.copy(from: source, to: fork) }

  /// Writes the drafts waiting to be saved, as the app quits.
  public func flush() async { await drafts.flush() }
}
