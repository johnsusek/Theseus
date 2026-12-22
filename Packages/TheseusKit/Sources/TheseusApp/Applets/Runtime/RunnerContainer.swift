import Darwin
import Foundation

/// The home macOS keeps for a pool runner under `~/Library/Containers`. macOS refuses to start a runner whose home has a top-level
/// link it did not make, and the runner's own wipe cannot run until the runner starts, so Theseus checks the home before each start.
enum RunnerContainer {
  /// The links macOS makes at the top of a container, each to the user's folder of the same name. The runner's wipe keeps these too.
  static let systemLinks: Set<String> = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]

  static func home(of bundleIdentifier: String) -> URL {
    URL.homeDirectory.appending(path: "Library/Containers/\(bundleIdentifier)/Data", directoryHint: .isDirectory)
  }

  /// Removes every top-level link but macOS's own and returns the names removed. A home macOS has not made yet is left alone.
  static func repair(_ home: URL) throws -> [String] {
    let names: [String]

    do {
      names = try FileManager.default.contentsOfDirectory(atPath: home.path)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    }

    var removed: [String] = []

    for name in names.sorted() {
      let item = home.appending(path: name)
      var info = stat()
      guard lstat(item.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      guard info.st_mode & S_IFMT == S_IFLNK else { continue }

      if systemLinks.contains(name), try FileManager.default.destinationOfSymbolicLink(atPath: item.path) == "../../../../\(name)" { continue }

      // The applet that made the link can also have locked it.
      let locks = UInt32(UF_IMMUTABLE | UF_APPEND)
      if info.st_flags & locks != 0, lchflags(item.path, info.st_flags & ~locks) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      guard unlink(item.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

      removed.append(name)
    }

    return removed
  }
}
