import ClaudeWorkspace
import Observation

/// A window's listed sessions, observable so the attention symbol follows each sidebar layout without laying the sidebar out again.
@MainActor @Observable
final class ListedSessions {
  var sessions: [Session] = []
}
