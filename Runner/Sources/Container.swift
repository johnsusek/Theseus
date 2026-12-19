import Foundation

/// Clears a runner slot's container when the host assigns it to another artifact.
enum Container {
  private static let systemLinks: Set<String> = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]
  private static let systemFolders: Set<String> = ["Library", "Library/Preferences", "tmp"]

  static func empty(in home: URL = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)) throws {
    for name in try FileManager.default.contentsOfDirectory(atPath: home.path) {
      try clear(name, in: home)
    }
  }

  private static func clear(_ relative: String, in home: URL) throws {
    let item = home.appending(path: relative)
    let manager = FileManager.default
    var info = stat()
    guard lstat(item.path, &info) == 0 else {
      if errno == ENOENT { return }

      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    let type = info.st_mode & S_IFMT
    let flags = info.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND)

    if type == S_IFLNK, systemLinks.contains(relative) { return }

    if flags != info.st_flags, lchflags(item.path, flags) != 0 {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    if type == S_IFDIR {
      do {
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.path)
      } catch CocoaError.fileWriteNoPermission {}

      for child in try manager.contentsOfDirectory(atPath: item.path) {
        try clear("\(relative)/\(child)", in: home)
      }

      if systemFolders.contains(relative) { return }
    }

    do {
      try manager.removeItem(at: item)
    } catch CocoaError.fileWriteNoPermission where relative.hasPrefix("Library/Preferences/") && flags == info.st_flags {
      // macOS protects the preference files it puts here from changes inside the sandbox.
      return
    }
  }
}
