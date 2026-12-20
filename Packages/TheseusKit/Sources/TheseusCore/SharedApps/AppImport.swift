import Foundation

/// Copies a linked app's files out of an unpacked archive. Only regular `*.swift`, `*.json` and `*.md` files come across, and hidden
/// files and folders are passed over; a symlink, hard link, device or other special file anywhere else under the app's path refuses
/// the whole app.
public enum AppImport {
  public static let fileLimit = 200
  public static let byteLimit = 5 << 20
  static let kept: Set = ["swift", "json", "md"]

  public struct Refusal: LocalizedError, Equatable {
    public let errorDescription: String?

    init(_ message: String) { errorDescription = message }
  }

  static var byteLimitRefusal: Refusal {
    Refusal(String(localized: .appImportByteCount))
  }

  /// The app's files under `path` in `root`, relative to that folder, after every check passed.
  public static func files(in root: URL, path: String) throws -> [String] {
    let base = path.isEmpty ? root : root.appending(path: path, directoryHint: .isDirectory)
    let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
    let resolvedBase = base.resolvingSymlinksInPath().standardizedFileURL.path
    guard resolvedBase == resolvedRoot || resolvedBase.hasPrefix(resolvedRoot + "/") else {
      throw Refusal(String(localized: .appImportOutside))
    }

    var found: [String] = []
    var bytes = 0

    try walk(base, relative: "") { relative, size in
      found.append(relative)
      bytes += size

      guard found.count <= fileLimit else { throw Refusal(String(localized: .appImportFileCount(count: fileLimit))) }
      guard bytes <= byteLimit else { throw byteLimitRefusal }
    }

    guard found.contains(LocalArtifact.manifestFilename) else { throw Refusal(String(localized: .appImportManifestMissing(name: LocalArtifact.manifestFilename))) }

    return found.sorted()
  }

  /// Checks the app under `path` in `root`, then copies its files into `destination`, which must not exist yet.
  public static func copy(from root: URL, path: String, to destination: URL) throws {
    let base = path.isEmpty ? root : root.appending(path: path, directoryHint: .isDirectory)
    let manager = FileManager.default

    let retained = try files(in: root, path: path)

    for relative in retained {
      let target = destination.appending(path: relative)

      try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(contentsOf: base.appending(path: relative)).write(to: target, options: .withoutOverwriting)
    }

    let artifact = try LocalArtifact.read(destination)
    let retainedPaths = Set(retained.map { destination.appending(path: $0).standardizedFileURL.path })

    guard artifact.isNative, ExtensionSources.files(in: destination).contains(where: { retainedPaths.contains($0.path) }) else {
      throw Refusal(String(localized: .appImportNoSwiftSources))
    }
  }

  private static func walk(_ folder: URL, relative: String, found: (String, Int) throws -> Void) throws {
    var info = stat()
    guard lstat(folder.path, &info) == 0 else { throw Refusal(String(localized: .appImportFolderMissing)) }
    guard info.st_mode & S_IFMT == S_IFDIR else { throw Refusal(String(localized: .appImportNotFolder)) }

    for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where !name.hasPrefix(".") {
      let item = folder.appending(path: name)
      let path = relative.isEmpty ? name : "\(relative)/\(name)"

      guard lstat(item.path, &info) == 0 else { throw Refusal(String(localized: .appImportUnreadable(path: path))) }

      switch info.st_mode & S_IFMT {
      case S_IFDIR:
        try walk(item, relative: path, found: found)
      case S_IFREG:
        guard info.st_nlink == 1 else { throw Refusal(String(localized: .appImportHardLink(path: path))) }

        if kept.contains(item.pathExtension.lowercased()) { try found(path, Int(info.st_size)) }
      case S_IFLNK:
        throw Refusal(String(localized: .appImportSymbolicLink(path: path)))
      default:
        throw Refusal(String(localized: .appImportSpecialFile(path: path)))
      }
    }
  }
}
