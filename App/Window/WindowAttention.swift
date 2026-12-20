import AppKit
import ClaudeWorkspace
import Observation
import TheseusCore

/// The attention symbol shared by project windows. It considers only sessions listed in their sidebars.
@MainActor @Observable
final class WindowAttention: NSObject {
  enum Status { case none, unread, waiting }

  static let shared = WindowAttention()
  private(set) var status = Status.none
  private var revision = 0

  private override init() {
    super.init()

    for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(windowsChanged(_:)), name: name, object: nil)
    }

    keepCurrent(self) { attention in
      let next = attention.listedStatus()

      if attention.status != next { attention.status = next }
    }
  }

  @objc private func windowsChanged(_ notification: Notification) { revision += 1 }

  private func listedStatus() -> Status {
    _ = revision
    var result = Status.none

    for window in NSApp.orderedWindows {
      guard let host = window.windowController as? ProjectWindowController else { continue }

      for session in host.listedSessions where !session.isArchived {
        if session.activityState == .waiting { return .waiting }

        if session.isUnread { result = .unread }
      }
    }

    return result
  }
}

/// A window's listed sessions, observable so the attention symbol follows each sidebar layout without laying the sidebar out again.
@MainActor @Observable
final class ListedSessions {
  var sessions: [Session] = []
}
