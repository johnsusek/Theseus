import Foundation
import TheseusCore
import Triggers

/// An applet's File > Triggers, which lists its trigger files with how each stands. Choosing one pauses or resumes it, or for one that
/// waits for approval asks Theseus to show its approval. Theseus runs the triggers, as conversations in the applet's Claude panel.
extension DockHost {
  /// One trigger file as a menu item, checked while it is approved and runs.
  nonisolated static func menuItem(for file: URL, in registry: TriggerRegistry) -> ShellMenuItem {
    let fallback = file.deletingPathExtension().lastPathComponent
    let state: TriggerState
    var name = fallback

    do {
      let read = try TriggerFile.read(file)

      name = read.file.name
      state = registry.state(of: file.path, hash: read.hash)
    } catch let problem as TriggerFile.Problem {
      state = .problem(problem)
    } catch {
      state = .problem(.unreadable)
    }

    guard case .problem = state else { return ShellMenuItem(id: file.path, title: name, subtitle: state.label, isOn: state == .approved) }

    return ShellMenuItem(id: file.path, title: name, subtitle: state.label, isEnabled: false, help: state.label)
  }

  private func registry() -> TriggerRegistry? {
    do {
      return try triggerStore.readRegistry()
    } catch {
      log.error("Trigger registry not read: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Sends the applet's File > Triggers when it changed since the last send.
  func sendTriggers(_ applet: DockApplet) {
    guard let runner = applet.runner, let registry = registry() else { return }

    let items = TriggerFile.files(in: applet.folder).map { Self.menuItem(for: $0, in: registry) }
    guard applet.triggers != items else { return }

    applet.triggers = items
    runner.setTriggers(items)
  }

  /// File > Triggers: pauses or resumes an approved trigger, or asks Theseus for the approval of one that waits.
  func chooseTrigger(_ path: String, in applet: DockApplet) {
    guard applet.triggers?.contains(where: { $0.id == path && $0.isEnabled }) == true, let registry = registry() else { return }

    do {
      switch registry.state(of: path, hash: try TriggerFile.read(URL(filePath: path)).hash) {
      case .approved, .paused, .pausedAll:
        try triggerStore.updateRegistry { $0.triggers[path]?.paused.toggle() }
      case .unapproved, .edited:
        control?.post(.approveTrigger(applet: applet.id, path: path), startingTheseus: true)
      case .problem:
        return
      }
    } catch {
      log.error("Trigger \(path, privacy: .public) not changed: \(error.localizedDescription, privacy: .public)")
      applet.runner?.showProblem(AppletHostText.triggerFailed, detail: error.localizedDescription)
    }

    sendTriggers(applet)
  }

  /// Whether a dropped file starts a run: the applet has an approved, unpaused `on: attachments` trigger.
  func hasAttachmentTrigger(_ applet: DockApplet) -> Bool {
    guard let registry = registry() else { return false }

    return TriggerFile.files(in: applet.folder).contains { file in
      do {
        let read = try TriggerFile.read(file)

        return read.file.event == .attachments && registry.state(of: file.path, hash: read.hash) == .approved
      } catch {
        return false
      }
    }
  }
}
