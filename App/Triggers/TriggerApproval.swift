import AppKit
import FolderKit
import Triggers

/// A project window's trigger commands: New Trigger, and the trigger row's Approve, Revoke, Pause, Run Now and Show File, each of
/// whose items carries the trigger file's path. Approving shows what the file may do and its whole prompt in a sheet first.
@MainActor
final class TriggerApproval: NSObject {
  private let project: URL
  private unowned let triggers: Triggers
  private unowned let split: ProjectSplitController
  private unowned let navigator: ConversationNavigator
  private var window: NSWindow? { split.view.window }

  init(project: URL, triggers: Triggers, split: ProjectSplitController, navigator: ConversationNavigator) {
    self.project = project
    self.triggers = triggers
    self.split = split
    self.navigator = navigator
  }

  /// Writes a new trigger file into the project's trigger folder and opens it in the Viewer.
  @objc func newTrigger(_ sender: Any?) {
    let folder = TriggerFile.folder(in: project)
    let url = UniqueDestination.url(forFilename: String(localized: .triggerNewFile), in: folder)

    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data(TriggerFile.template.utf8).write(to: url, options: .withoutOverwriting)
    } catch {
      guard let window else { return }

      return NSAlert(error: error).beginSheetModal(for: window)
    }

    triggers.markNoticed(url.path)
    navigator.current?.showInViewer(.file(url))
  }

  @objc func approveTrigger(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }

    approveTrigger(at: path)
  }

  /// Shows the Triggers list and asks to approve the file at `path`.
  func approveTrigger(at path: String) {
    guard let window else { return }

    split.showSidebar(.triggers)

    let read: (file: TriggerFile, hash: String)

    do {
      read = try TriggerFile.read(URL(filePath: path))
    } catch {
      return NSAlert(error: error).beginSheetModal(for: window)
    }

    let alert = NSAlert()
    alert.messageText = String(localized: .triggerApproveTitle(name: read.file.name))
    alert.informativeText = triggerSummary(read.file)
    alert.addButton(withTitle: String(localized: .triggerApproveConfirm))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.accessoryView = promptView(read.file.prompt)
    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertFirstButtonReturn else { return }

      self?.triggers.approve(path, hash: read.hash)
    }
  }

  @objc func revokeTrigger(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }

    triggers.revoke(path)
  }

  @objc func toggleTriggerPaused(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }

    triggers.togglePaused(path)
  }

  @objc func runTriggerNow(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }

    triggers.runNow(path)
  }

  @objc func showTriggerFile(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }

    navigator.current?.showInViewer(.file(URL(filePath: path)))
  }

  /// What approving lets the file do, one line each: when it runs, the model, the permission mode, the tools allowed and the gate.
  private func triggerSummary(_ file: TriggerFile) -> String {
    let when: String

    switch file.event {
    case .schedule(let schedule):
      let next = schedule.next(after: .now).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: .triggerStateDone)
      when = String(localized: .triggerApproveSchedule(time: next))
    case .file(let target): when = String(localized: .triggerApproveFile(path: target.path))
    case .manual: when = String(localized: .triggerStateManual)
    case .attachments: when = String(localized: .triggerApproveAttachments)
    }

    let model = String(localized: .triggerApproveModel(model: file.model ?? String(localized: .triggerApproveDefault)))

    // An app's trigger runs confined like every conversation in the app, so it has no permissions, tools or gate of its own.
    if TriggerFile.isAppTrigger(file.path) { return [when, model].joined(separator: "\n") }

    return [
      when,
      model,
      String(localized: .triggerApprovePermissions(mode: file.permissionMode)),
      String(localized: .triggerApproveTools(tools: file.allow.isEmpty ? String(localized: .triggerApproveNone) : file.allow.joined(separator: ", "))),
      String(localized: .triggerApproveGate(gate: file.gate ?? String(localized: .triggerApproveNone)))
    ].joined(separator: "\n")
  }

  /// The prompt in a scrolling, read-only text view, so the whole of it is seen before approving.
  private func promptView(_ prompt: String) -> NSView {
    let scroll = NSTextView.scrollableTextView()
    scroll.frame = NSRect(x: 0, y: 0, width: 420, height: 220)
    scroll.borderType = .bezelBorder
    let text = scroll.documentView as? NSTextView
    text?.isEditable = false
    text?.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    text?.string = prompt
    return scroll
  }
}

extension AppDelegate {
  @objc func togglePauseAllTriggers(_ sender: Any?) { triggers.togglePausedAll() }
}
