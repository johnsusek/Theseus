import ClaudeWorkspace
import Observation

/// The open project windows, observable so what reads them follows windows opening and closing.
@MainActor @Observable
final class ProjectWindows {
  var all: [ProjectWindowController] = []
}

/// A window's listed sessions, observable so the attention symbol follows each sidebar layout without laying the sidebar out again.
@MainActor @Observable
final class ListedSessions {
  var sessions: [Session] = []
}
