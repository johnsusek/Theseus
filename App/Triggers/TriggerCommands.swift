import AppKit

/// The trigger row's menu commands. Each menu item carries the trigger file's path.
extension ProjectWindowController {
  @objc func armTrigger(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String, let window else { return }

    let read: (file: TriggerFile, hash: String)

    do {
      read = try TriggerFile.read(URL(filePath: path))
    } catch {
      return NSAlert(error: error).beginSheetModal(for: window)
    }

    let alert = NSAlert()
    alert.messageText = String(localized: .triggerArmTitle(name: read.file.name))
    alert.informativeText = triggerSummary(read.file)
    alert.addButton(withTitle: String(localized: .triggerArmConfirm))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.accessoryView = promptView(read.file.prompt)
    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertFirstButtonReturn else { return }

      self?.app.triggers.arm(path, hash: read.hash)
    }
  }

  @objc func disarmTrigger(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }

    app.triggers.disarm(path)
  }

  @objc func toggleTriggerPaused(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }

    app.triggers.togglePaused(path)
  }

  @objc func runTriggerNow(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }

    app.triggers.runNow(path)
  }

  @objc func showTriggerFile(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }

    current?.showInViewer(.file(URL(filePath: path)))
  }

  /// What arming lets the file do, one line each: when it runs, the model, the permission mode, the tools allowed and the gate.
  private func triggerSummary(_ file: TriggerFile) -> String {
    let when: String

    switch file.event {
    case .schedule(let schedule):
      let next = schedule.next(after: .now).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: .triggerStateDone)
      when = String(localized: .triggerArmSchedule(time: next))
    case .file(let target): when = String(localized: .triggerArmFile(path: target.path))
    case .manual: when = String(localized: .triggerStateManual)
    }

    return [
      when,
      String(localized: .triggerArmModel(model: file.model ?? String(localized: .triggerArmDefault))),
      String(localized: .triggerArmPermissions(mode: file.permissionMode)),
      String(localized: .triggerArmTools(tools: file.allow.isEmpty ? String(localized: .triggerArmNone) : file.allow.joined(separator: ", "))),
      String(localized: .triggerArmGate(gate: file.gate ?? String(localized: .triggerArmNone)))
    ].joined(separator: "\n")
  }

  /// The prompt in a scrolling, read-only text view, so the whole of it is seen before arming.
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
