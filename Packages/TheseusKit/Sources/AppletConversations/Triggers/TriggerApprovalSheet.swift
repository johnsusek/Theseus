import AppKit
import Triggers

/// Asks on an applet's panel to approve a trigger file, showing when it runs, its model and its whole prompt first. An applet's trigger
/// runs confined like every conversation in the applet, so it has no permissions, tools or gate of its own to show.
@MainActor
enum TriggerApprovalSheet {
  static func ask(_ path: String, on window: NSWindow, store: TriggerStore, approved: @escaping () -> Void) {
    let read: (file: TriggerFile, hash: String)

    do {
      read = try TriggerFile.read(URL(filePath: path))
    } catch {
      return NSAlert(error: error).beginSheetModal(for: window)
    }

    let alert = NSAlert()
    let scroll = NSTextView.scrollableTextView()
    let text = scroll.documentView as? NSTextView

    alert.messageText = String(localized: .triggerApproveTitle(name: read.file.name))
    alert.informativeText = [when(read.file), String(localized: .triggerApproveModel(model: read.file.model ?? String(localized: .triggerApproveDefault)))].joined(separator: "\n")
    alert.addButton(withTitle: String(localized: .triggerApproveConfirm))
    alert.addButton(withTitle: String(localized: .commonCancel))
    scroll.frame = NSRect(x: 0, y: 0, width: 420, height: 220)
    scroll.borderType = .bezelBorder
    text?.isEditable = false
    text?.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    text?.string = read.file.prompt
    alert.accessoryView = scroll
    alert.beginSheetModal(for: window) { response in
      guard response == .alertFirstButtonReturn else { return }

      do {
        // By the hash of its text, so an edit since leaves it unapproved.
        try store.updateRegistry { $0.triggers[path] = TriggerRegistry.Entry(hash: read.hash, approvedAt: .now) }
      } catch {
        return NSAlert(error: error).beginSheetModal(for: window)
      }

      approved()
    }
  }

  private static func when(_ file: TriggerFile) -> String {
    switch file.event {
    case .schedule(let schedule):
      let next = schedule.next(after: .now).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: .triggerStateDone)

      return String(localized: .triggerApproveSchedule(time: next))
    case .file(let target): return String(localized: .triggerApproveFile(path: target.path))
    case .manual: return String(localized: .triggerStateManual)
    case .attachments: return String(localized: .triggerApproveAttachments)
    }
  }
}
