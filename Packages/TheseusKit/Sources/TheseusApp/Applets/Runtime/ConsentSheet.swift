import AppKit

/// The sheet that asks the user to let an applet do something. Return does nothing and the confirming button stays disabled for
/// the first half second, so a key press meant for the view underneath can't confirm a sheet the applet raised at that moment.
@MainActor
enum ConsentSheet {
  /// Whether the user clicked `confirm`. Cancel takes Escape, and closing `window` ends the sheet as cancelled.
  static func ask(_ message: String, detail: String, confirm: String, in window: NSWindow) async -> Bool {
    let alert = alert(message, detail: detail, confirm: confirm)
    let sheet = alert.window
    let center = NotificationCenter.default
    let closing = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak window, weak sheet] _ in
      MainActor.assumeIsolated {
        guard let window, let sheet, sheet.sheetParent === window else { return }

        window.endSheet(sheet, returnCode: .abort)
      }
    }
    defer { center.removeObserver(closing) }

    return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
  }

  private static func alert(_ message: String, detail: String, confirm: String) -> NSAlert {
    let alert = NSAlert()

    alert.messageText = message
    alert.informativeText = detail
    let confirming = alert.addButton(withTitle: confirm)
    confirming.keyEquivalent = ""
    confirming.isEnabled = false
    alert.addButton(withTitle: String(localized: .commonCancel)).keyEquivalent = "\u{1b}"

    Task {
      do {
        try await Task.sleep(for: .milliseconds(500))
      } catch {
        return
      }

      confirming.isEnabled = true
    }

    return alert
  }
}
