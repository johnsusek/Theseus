import AppKit
import TheseusCore

/// Puts up an error as a sheet on `window`, bringing the window forward, or logs it when there is no window to show it on.
@MainActor
package func showError(_ error: any Error, as title: String, on window: NSWindow?) {
  guard let window else { return log.error("\(title, privacy: .public): \(error.localizedDescription, privacy: .public)") }

  let alert = NSAlert()
  alert.alertStyle = .warning
  alert.messageText = title
  alert.informativeText = error.localizedDescription
  // A sheet needs its window on screen, so a background tab comes forward.
  window.makeKeyAndOrderFront(nil)
  alert.beginSheetModal(for: window)
}

/// Asks a question with `confirm` and Cancel as a sheet on `window`, or app-modal when there is none, and answers whether the person
/// chose `confirm`. A sheet ends as a Cancel when its window closes or the asking task is cancelled.
@MainActor
package func confirm(_ title: String, detail: String = "", confirm: String, on window: NSWindow?) async -> Bool {
  let alert = question(title, detail: detail, confirm: confirm)

  guard let window else { return alert.runModal() == .alertFirstButtonReturn }

  return await sheet(alert, on: window) == .alertFirstButtonReturn
}

/// Asks for a line of text in a field starting at `initial`, as a sheet on `window`, and answers nil on Cancel.
@MainActor
package func askText(_ title: String, detail: String = "", initial: String, confirm: String, width: CGFloat = 260, on window: NSWindow) async -> String? {
  let alert = question(title, detail: detail, confirm: confirm)
  let field = NSTextField(string: initial)

  field.frame = NSRect(x: 0, y: 0, width: width, height: 22)
  alert.accessoryView = field
  alert.window.initialFirstResponder = field
  return await sheet(alert, on: window) == .alertFirstButtonReturn ? field.stringValue : nil
}

@MainActor
private func question(_ title: String, detail: String, confirm: String) -> NSAlert {
  let alert = NSAlert()

  alert.messageText = title
  alert.informativeText = detail
  alert.addButton(withTitle: confirm)
  alert.addButton(withTitle: String(localized: .Components.commonCancel)).keyEquivalent = "\u{1b}"
  return alert
}

@MainActor
private func sheet(_ alert: NSAlert, on window: NSWindow) async -> NSApplication.ModalResponse {
  let sheet = alert.window
  let center = NotificationCenter.default
  let closing = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak window, weak sheet] _ in
    MainActor.assumeIsolated {
      guard let window, let sheet, sheet.sheetParent === window else { return }

      window.endSheet(sheet, returnCode: .abort)
    }
  }
  defer { center.removeObserver(closing) }

  return await withTaskCancellationHandler {
    await alert.beginSheetModal(for: window)
  } onCancel: {
    Task { @MainActor in
      if sheet.sheetParent === window { window.endSheet(sheet, returnCode: .abort) }
    }
  }
}
