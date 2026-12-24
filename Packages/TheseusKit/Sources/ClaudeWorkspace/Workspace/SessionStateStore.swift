/// What the app keeps by session id beside the workspace's records, in stores of a layer above the workspace, such as a conversation's
/// Viewer tabs and draft. The workspace hands it every session it forgets and every fork it starts.
@MainActor
public protocol SessionStateStore: AnyObject {
  /// Every session it keeps something for, which a reload forgets when the session is gone.
  var sessionIds: Set<String> { get }
  /// Drops what it keeps for these session ids.
  func forget(_ sessions: Set<String>)
  /// `fork` started with `source`'s conversation, so it keeps what goes with the prompts it carries once `source` is forgotten.
  func forked(_ source: String, as fork: String)
}
