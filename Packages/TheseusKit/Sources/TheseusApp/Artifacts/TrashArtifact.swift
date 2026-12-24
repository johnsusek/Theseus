import AppKit
import FolderKit
import TheseusCore

extension AppServices {
  /// Moves the artifact in `folder` to the Trash. A Dock applet quits first and goes with its bundle; a library artifact goes with its
  /// entry; the rest stop, lose their approval and close in every Viewer.
  func trashArtifact(_ folder: URL) async throws {
    let folder = LocalArtifact.canonicalFolder(folder)

    if AppletBundle.isDocked(folder) { return try await appletProcesses.trash(folder) }

    let trashed = LocalArtifacts.isInLibrary(folder) ? AppletBundle.entry(of: folder) : folder
    try FileManager.default.trashItem(at: trashed, resultingItemURL: nil)
    FileOperations.didRemove([trashed])
    applets.forgetApplet(folder)
    sessionStores.shownApplets.forget(folder)

    let applet = LocalArtifact.id(for: folder)

    for conversation in windows.conversations { conversation.viewer.closeApplet(applet) }
  }
}
