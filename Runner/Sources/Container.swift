import Foundation

/// Clears a runner slot's container when the host assigns it to another artifact.
enum Container {
  private static let systemLinks: Set<String> = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]
  private static let systemFolders: Set<String> = ["Library", "Library/Preferences", "tmp"]

  static func empty(in home: URL = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)) throws {
    let bundleID = Bundle.main.bundleIdentifier
    let slot = bundleID?.split(separator: ".").last.flatMap { Int($0) }
    guard let bundleID, let slot, (1...8).contains(slot), bundleID == "net.johnsolo.Theseus.runner.\(slot)" else {
      throw CocoaError(.fileWriteInvalidFileName)
    }

    try clearContents(of: home, preserveSystemEntries: true)

    let keys = [_CS_DARWIN_USER_CACHE_DIR, _CS_DARWIN_USER_TEMP_DIR]
    let families = Set(keys.compactMap { directoriesFamily($0, bundleID: bundleID, home: home) })

    for family in families {
      try clearSlotDirectory(family.appending(path: "C/\(bundleID)", directoryHint: .isDirectory))
      try clearSlotDirectory(family.appending(path: "T/\(bundleID)", directoryHint: .isDirectory))
    }
  }

  private static func clearSlotDirectory(_ root: URL) throws {
    var info = stat()

    if lstat(root.path, &info) == -1 {
      if errno == ENOENT { return }

      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    guard info.st_mode & S_IFMT == S_IFDIR, root.resolvingSymlinksInPath().path == root.path else {
      throw CocoaError(.fileWriteInvalidFileName)
    }

    try clearContents(of: root, preserveSystemEntries: false)
  }

  private static func directoriesFamily(_ key: Int32, bundleID: String, home: URL) -> URL? {
    let length = confstr(key, nil, 0)
    guard length > 1 else { return nil }

    var buffer = [CChar](repeating: 0, count: length)
    guard confstr(key, &buffer, length) == length else { return nil }

    let path = String(decoding: buffer.dropLast().map(UInt8.init(bitPattern:)), as: UTF8.self)
    let url = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
    let parent = url.lastPathComponent == bundleID ? url.deletingLastPathComponent() : url
    let canonical = parent.resolvingSymlinksInPath()
    guard !canonical.path.hasPrefix(home.resolvingSymlinksInPath().path + "/") else { return nil }

    let components = canonical.pathComponents
    let directory = key == _CS_DARWIN_USER_CACHE_DIR ? "C" : "T"
    guard components.count == 7, Array(components.prefix(4)) == ["/", "private", "var", "folders"],
          components.last == directory else { return nil }

    return canonical.deletingLastPathComponent()
  }

  private static func clearContents(of root: URL, preserveSystemEntries: Bool) throws {
    try clearACL(of: root)

    for name in try FileManager.default.contentsOfDirectory(atPath: root.path) {
      try clear(name, in: root, preserveSystemEntries: preserveSystemEntries)
    }
  }

  /// Removes an item's extended ACL, which can deny its removal or a directory's listing. An item without one is left alone, since
  /// the sandbox can refuse the call on entries macOS protects.
  private static func clearACL(of item: URL) throws {
    guard let acl = acl_get_link_np(item.path, ACL_TYPE_EXTENDED) else {
      if errno == ENOENT { return }

      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }

    var entry: acl_entry_t?
    guard acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == 0 else { return }
    guard let empty = acl_init(0) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOMEM) }
    defer { acl_free(UnsafeMutableRawPointer(empty)) }

    if acl_set_link_np(item.path, ACL_TYPE_EXTENDED, empty) != 0 {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  private static func clear(_ relative: String, in home: URL, preserveSystemEntries: Bool) throws {
    let item = home.appending(path: relative)
    let manager = FileManager.default
    var info = stat()
    guard lstat(item.path, &info) == 0 else {
      if errno == ENOENT { return }

      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    let type = info.st_mode & S_IFMT
    let flags = info.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND)

    // macOS points each system link out of the container to the folder of the same name; any other target is the previous artifact's.
    if preserveSystemEntries, type == S_IFLNK, systemLinks.contains(relative),
       try manager.destinationOfSymbolicLink(atPath: item.path) == "../../../../\(relative)" { return }

    if flags != info.st_flags, lchflags(item.path, flags) != 0 {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    try clearACL(of: item)

    if type == S_IFDIR {
      do {
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: item.path)
      } catch CocoaError.fileWriteNoPermission {}

      for child in try manager.contentsOfDirectory(atPath: item.path) {
        try clear("\(relative)/\(child)", in: home, preserveSystemEntries: preserveSystemEntries)
      }

      if preserveSystemEntries, systemFolders.contains(relative) { return }
    }

    let protectedPreference = preserveSystemEntries && type != S_IFDIR && relative == "Library/Preferences/\(item.lastPathComponent)"

    // With its ACL, flags and the folder's mode reset, only the sandbox can refuse this, for the preference files macOS keeps here.
    do {
      try manager.removeItem(at: item)
    } catch CocoaError.fileWriteNoPermission where protectedPreference {
      return
    }
  }
}
