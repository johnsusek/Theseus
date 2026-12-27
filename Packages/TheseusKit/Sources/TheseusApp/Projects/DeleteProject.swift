import AppKit
import ClaudeWorkspace
import TheseusCore
import TheseusUI

extension AppServices {
  /// Asks in `window`, then deletes a project made by name alone: its folder goes to the Trash, its windows close and its conversations
  /// are archived. A project with a conversation at work, or whose folder can't be moved, stays as it was.
  func deleteProject(_ path: URL, in window: NSWindow) {
    let project = workspace.project(at: path)
    let alert = NSAlert()
    alert.messageText = String(localized: .projectDeleteTitle(name: project.name))
    alert.informativeText = String(localized: .projectDeleteDetail)
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.addButton(withTitle: String(localized: .projectDeleteConfirm)).hasDestructiveAction = true

    Task {
      guard await alert.beginSheetModal(for: window) == .alertSecondButtonReturn else { return }

      let hosts = { [windows] in windows.all.filter { $0.project.standardizedFileURL.path == project.path.path } }

      do {
        // Checked before the edits are asked about, so a refusal never follows a discard.
        try workspace.checkDeletion(of: project)

        // Unsaved edits in the Viewer have nowhere to be saved once the folder is gone.
        for host in hosts() where host.viewer.drafts.hasUnsaved {
          guard await host.viewer.drafts.confirmClosing(in: host.window) else { return }
        }

        try workspace.trashFolder(of: project)
      } catch {
        return showError(error, as: String(localized: .projectDeleteFailed(name: project.name)), on: window)
      }

      previewServers.stopAll(in: project.path)

      for host in hosts() { host.window?.close() }

      do {
        try await workspace.archiveDeleted(project)
      } catch {
        // The window that asked may have been the project's own, so this one stands alone.
        let alert = NSAlert(error: error)
        alert.messageText = String(localized: .projectDeleteArchiveFailed(name: project.name))
        alert.informativeText = error.localizedDescription
        alert.runModal()
      }
    }
  }
}

extension ProjectDeletionError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .running: String(localized: .projectDeleteRunning)
    case .openElsewhere: String(localized: .projectDeleteOpenElsewhere)
    }
  }
}
