import Foundation

/// The runner's sandbox container, which every artifact the slot runs shares across processes. Before a slot runs an artifact other
/// than the one it ran last, the runner empties the container, so one artifact never reads what another left there.
enum Container {
  /// Names the artifact the container last held. It sits at the top of the container, outside the folders that are emptied.
  private static let marker = URL(filePath: NSHomeDirectory()).appending(path: ".theseus-artifact")

  /// Empties the container unless it last held `folder`, then records `folder`. Throws when the container could not be emptied, so the
  /// build does not load.
  static func claim(for folder: String) throws {
    let held: String?

    do {
      held = try String(contentsOf: marker, encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile {
      held = nil
    }

    guard held != folder else { return }

    try empty()
    try Data(folder.utf8).write(to: marker, options: .atomic)
  }

  /// Removes every file in the container but the links macOS makes to the user's folders, which the sandbox does not let the runner
  /// follow anyway. Top-level folders such as Library and tmp stay, emptied, since the system expects to find them.
  private static func empty() throws {
    let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)

    for item in try FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]) {
      try clear(item, keepFolder: true)
    }
  }

  /// Removes `item`, emptying a folder first. The sandbox protects what it makes inside the container, such as Library/Preferences and
  /// the security plists in it, which no artifact could have written, so an item that refuses removal stays.
  private static func clear(_ item: URL, keepFolder: Bool) throws {
    let manager = FileManager.default
    let values = try item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])

    if values.isSymbolicLink == true, keepFolder { return }

    if values.isDirectory == true, values.isSymbolicLink != true {
      // An artifact could make a folder read-only so the next one finds its files; the sandbox's own folders refuse the change.
      do {
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.path)
      } catch CocoaError.fileWriteNoPermission {}

      for child in try manager.contentsOfDirectory(at: item, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey]) {
        try clear(child, keepFolder: false)
      }

      if keepFolder { return }
    }

    do {
      try manager.removeItem(at: item)
    } catch CocoaError.fileWriteNoPermission {
      return
    }
  }
}
