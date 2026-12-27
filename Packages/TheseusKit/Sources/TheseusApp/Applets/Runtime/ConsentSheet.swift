import AppKit
import TheseusCore

/// The sheet that asks the user to let an applet do something. Return does nothing and the confirming button stays disabled for
/// the first half second, so a key press meant for the view underneath can't confirm a sheet the applet raised at that moment.
@MainActor
struct ConsentSheet {
  let message: String
  let preview: String
  let confirm: String

  init?(request: ContextRequest, applet: String, conversation: String?) throws {
    switch request {
    case .insertIntoPrompt(let text):
      guard let conversation else { throw ToolFailure("The window shows no conversation.") }
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolFailure("insertIntoPrompt(_:) takes text that is not blank.") }
      guard text.utf8.count <= 64 << 10 else { throw ToolFailure("The applet cannot insert more than 64 KB.") }

      message = String(localized: .appletInsertQuestion(name: applet, conversation: conversation))
      preview = text
      confirm = String(localized: .appletInsertConfirm)
    case .sendToClaude(let text):
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolFailure("sendToClaude(_:) takes text that is not blank.") }
      guard text.utf8.count <= AppletWatchList.sendLimit else { throw ToolFailure("sendToClaude(_:) takes at most 64 KB of text.") }

      message = String(localized: .appletSendQuestion(name: applet))
      preview = text
      confirm = String(localized: .appletSendConfirm)
    case .copy(let text):
      guard !text.isEmpty, text.utf8.count <= RunnerContents.clipboardLimit else { throw ToolFailure("Copy between 1 byte and 64 KB of text.") }

      message = String(localized: .appletCopyQuestion(name: applet))
      preview = text
      confirm = String(localized: .menuEditCopy)
    case .open(let url):
      guard ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw ToolFailure("open(_:) takes an http or https address.") }
      guard url.absoluteString.utf8.count <= 2048 else { throw ToolFailure("open(_:) takes addresses of at most 2,048 bytes.") }

      message = String(localized: .appletLinkQuestion(name: applet))
      preview = url.absoluteString
      confirm = String(localized: .appletApprovalOpen)
    case .ask, .openTab, .pickFiles:
      return nil
    }
  }

  /// Cancel takes Escape, and closing the window cancels the request.
  func ask(in window: NSWindow) async -> Bool {
    let alert = makeAlert()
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

  private func makeAlert() -> NSAlert {
    let alert = NSAlert()

    alert.messageText = message
    let scroll = NSTextView.scrollableTextView()
    scroll.frame = NSRect(x: 0, y: 0, width: 420, height: preview.utf8.count > 200 || preview.contains(where: \.isNewline) ? 200 : 84)
    scroll.borderType = .bezelBorder
    let text = scroll.documentView as! NSTextView
    text.isEditable = false
    text.isRichText = false
    text.font = .systemFont(ofSize: NSFont.systemFontSize)
    text.string = preview
    alert.accessoryView = scroll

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
