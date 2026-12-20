import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore

/// The attention symbol shared by project windows. It considers only sessions listed in their sidebars.
@MainActor @Observable
final class WindowAttention {
  enum Status { case none, unread, waiting }

  private(set) var status = Status.none

  init(app: AppDelegate) {
    keepCurrent(self) { [unowned app] attention in
      let next = attention.listedStatus(in: app.windows)

      if attention.status != next { attention.status = next }
    }
  }

  private func listedStatus(in windows: [ProjectWindowController]) -> Status {
    var result = Status.none

    for host in windows {
      for session in host.listedSessions where !session.isArchived {
        if session.activityState == .waiting { return .waiting }

        if session.isUnread { result = .unread }
      }
    }

    return result
  }
}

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
