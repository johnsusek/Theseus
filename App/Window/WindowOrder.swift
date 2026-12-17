import AppKit
import Observation

/// Counts the times any window was shown, hidden or closed, so an observer that reads `NSApp.orderedWindows` can also read
/// `revision` and run again when that list changes.
@MainActor @Observable
final class WindowOrder {
  static let shared = WindowOrder()
  private(set) var revision = 0

  private init() {
    for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
      Task { [weak self] in
        for await _ in NotificationCenter.default.notifications(named: name) { self?.revision += 1 }
      }
    }
  }
}
