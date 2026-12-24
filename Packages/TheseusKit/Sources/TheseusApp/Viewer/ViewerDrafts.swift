import AppKit
import TheseusCore
import TheseusUI

/// The unsaved edits of the files in a Viewer's tabs, which its file view holds, and every alert the Viewer puts up before a change
/// would close, reload or lose them.
@MainActor
final class ViewerDrafts {
  private let files: ViewerFileView
  private weak var viewer: Viewer?
  /// An alert about drafts is up, so another does not ask over it.
  private var isAsking = false

  init(files: ViewerFileView, viewer: Viewer) {
    self.files = files
    self.viewer = viewer
  }

  var hasUnsaved: Bool { files.hasDirtyDrafts }

  /// The draft of the file at `url`, while it has unsaved edits.
  func unsaved(at url: URL?) -> URL? { files.dirtyDraftURL(at: url) }

  func unsaved(at urls: some Sequence<URL>) -> [URL] { files.dirtyDraftURLs(at: urls) }

  func save(_ url: URL) throws { try files.saveDraft(at: url) }

  /// Lets go of a file's draft once nothing shows it.
  func close(_ url: URL) { files.closeDraft(at: url) }

  /// Asks to save or discard the unsaved edits in `urls`, or in every file, and does what the user picks. Saving or discarding updates
  /// the drafts, which other conversations' Viewers share, so none of them asks about the same edits again.
  func confirmClosing(_ urls: [URL]? = nil, in window: NSWindow?) async -> Bool {
    let urls = urls ?? files.dirtyDraftURLs
    guard let first = urls.first else { return true }
    let checks = urls.map { ($0, files.discardCheck(at: $0)) }

    let alert = NSAlert()
    alert.messageText = String(localized: urls.count == 1 ? .viewerUnsavedFile(name: first.lastPathComponent) : .viewerUnsavedFiles(count: urls.count))
    alert.addButton(withTitle: String(localized: urls.count == 1 ? .menuFileSave : .viewerSaveAllFiles))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.addButton(withTitle: String(localized: .viewerDiscardChanges)).hasDestructiveAction = true

    // The draft can sit in a conversation or tab that is not on screen, where the alert alone does not say which edit it means.
    let isShown = viewer.map { $0.isVisible && $0.selected?.fileURL == first && NSApp.isActive && $0.conversation.window?.isVisible == true } ?? false

    if !isShown { alert.addButton(withTitle: String(localized: .viewerReviewChanges)) }

    switch await response(to: alert, in: window) {
    case .alertFirstButtonReturn:
      for url in urls {
        do {
          try files.saveDraft(at: url)
        } catch {
          // Quit and Save All ask with no window, so the failing draft comes forward and the error names it.
          reveal(url)
          let alert = NSAlert()
          alert.alertStyle = .warning
          alert.messageText = String(localized: .viewerSaveNamedFileFailed(name: url.lastPathComponent))
          alert.informativeText = error.localizedDescription
          _ = await response(to: alert, in: viewer?.conversation.window ?? window)
          return false
        }
      }

      return true
    case .alertThirdButtonReturn:
      if let (url, _) = checks.first(where: { url, check in
        guard let check else { return true }

        return !files.canDiscard(check, at: url)
      }) {
        reveal(url)
        return false
      }

      for url in urls { files.discardDraft(at: url) }

      return true
    case NSApplication.ModalResponse(NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
      reveal(first)
      return false
    default:
      return false
    }
  }

  /// Reloads the file in the tab `id` from disk. Unsaved edits go only when the user discards them, the tab is still selected, and
  /// they are still the edits the alert asked about.
  func reloadFile(_ url: URL, tab id: String) {
    guard let viewer else { return }
    guard let draft = files.dirtyDraftURL(at: url) else { return viewer.viewController.reloadFile() }
    guard let check = files.discardCheck(at: draft) else { return }

    Task { [weak self, weak viewer] in
      guard let self, let viewer, await confirmReloading(draft, in: viewer.conversation.window), !viewer.isClosed, id == viewer.selectedId else { return }
      guard files.canDiscard(check, at: draft) else { return }

      viewer.viewController.reloadFile(discardingDraft: true)
    }
  }

  private func confirmReloading(_ url: URL, in window: NSWindow?) async -> Bool {
    let alert = NSAlert()
    alert.messageText = String(localized: .viewerReloadFileTitle)
    alert.informativeText = String(localized: .viewerReloadFileDetail(name: url.lastPathComponent))
    alert.addButton(withTitle: String(localized: .commonCancel))
    alert.addButton(withTitle: String(localized: .viewerDiscardChanges)).hasDestructiveAction = true
    return await response(to: alert, in: window) == .alertSecondButtonReturn
  }

  /// Brings the Viewer's conversation forward with the file's tab selected.
  private func reveal(_ url: URL) {
    guard let viewer else { return }

    let conversation = viewer.conversation
    conversation.projectWindow.navigator.show(conversation)
    conversation.projectWindow.window?.makeKeyAndOrderFront(nil)
    NSApp.activate()
    viewer.show(.file(url))
  }

  private func response(to alert: NSAlert, in window: NSWindow?) async -> NSApplication.ModalResponse? {
    guard !isAsking else { return nil }

    isAsking = true
    defer { isAsking = false }
    guard let window, window.isVisible else { return alert.runModal() }

    return await alert.beginSheetModal(for: window)
  }
}
