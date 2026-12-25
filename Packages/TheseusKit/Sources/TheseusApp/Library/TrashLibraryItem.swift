import AppKit
import FolderKit
import TheseusCore

extension AppServices {
  /// Moves the library item in `folder` to the Trash. A Dock applet quits first and goes with its bundle; one in the applet library goes with its
  /// entry; the rest stop, lose their approval and close in every Viewer.
  func trashLibraryItem(_ folder: URL) async throws {
    let folder = Library.Item.canonicalFolder(folder)

    if AppletBundle.isDocked(folder) { return try await appletProcesses.trash(folder) }

    let trashed = Library.isInAppletLibrary(folder) ? AppletBundle.entry(of: folder) : folder
    try FileManager.default.trashItem(at: trashed, resultingItemURL: nil)
    FileOperations.didRemove([trashed])
    applets.forgetApplet(folder)
    sessionStores.shownApplets.forget(folder)

    let applet = Library.Item.id(for: folder)

    for viewer in windows.viewers { viewer.closeApplet(applet) }
  }
}
