import AppKit
import FolderKit
import TheseusCore

extension AppServices {
  /// Moves the library item in `folder` to the Trash. It stops, loses its approval and closes in every Viewer.
  func trashLibraryItem(_ folder: URL) async throws {
    let folder = Library.Item.canonicalFolder(folder)

    try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
    FileOperations.didRemove([folder])
    applets.forgetApplet(folder)

    let applet = Library.Item.id(for: folder)

    for viewer in windows.viewers { viewer.closeApplet(applet) }
  }
}
