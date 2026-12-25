import CoreFoundation
import Foundation
import TheseusCore

/// The question an applet's link raises. The agent has no windows, so the system draws the alert, in a process the applet cannot reach.
/// Return and Escape cancel, and an Open that comes in the first half second counts as cancelled, so a click or key press meant for the
/// applet's window cannot confirm an alert the applet raised at that moment.
enum LinkConsent {
  /// Whether the person clicked Open. `icon` is the applet's own, so the alert shows whose link it is.
  static func ask(_ message: String, detail: String, icon: URL?) async -> Bool {
    await Task.detached {
      var keys: [String: Any] = [
        kCFUserNotificationAlertHeaderKey as String: message,
        kCFUserNotificationAlertMessageKey as String: detail,
        kCFUserNotificationDefaultButtonTitleKey as String: AppletHostText.linkCancel,
        kCFUserNotificationAlternateButtonTitleKey as String: AppletHostText.linkOpen
      ]

      if let icon { keys[kCFUserNotificationIconURLKey as String] = icon }

      var failure: Int32 = 0
      var response: CFOptionFlags = 0
      let shown = ContinuousClock.now
      guard let alert = CFUserNotificationCreate(nil, 0, kCFUserNotificationNoteAlertLevel, &failure, keys as CFDictionary), failure == 0,
            CFUserNotificationReceiveResponse(alert, 0, &response) == 0 else {
        log.error("Link question not shown (\(failure, privacy: .public))")
        return false
      }

      return response & 0x3 == kCFUserNotificationAlternateResponse && shown.duration(to: .now) >= .milliseconds(500)
    }.value
  }
}
