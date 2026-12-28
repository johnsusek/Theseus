import Darwin
import Foundation

/// The bytes that an approval covers and the compiler receives.
public struct AppletSnapshot: Sendable {
  public let check: ManifestCheck
  public let hashes: [String: String]
  public let files: [String: Data]

  public init(in folder: URL) throws {
    let root = Library.Item.canonicalFolder(folder)
    guard Library.Item.isApplet(root), let realRoot = realpath(root.path, nil) else { throw ToolFailure(Library.Item.appletLocation) }
    defer { free(realRoot) }

    // URL standardization abbreviates /private/var to /var. O_NOFOLLOW_ANY needs the full path.
    let rootPath = String(cString: realRoot)

    let manifest = try Library.Item.manifestData(in: root)
    check = try ManifestCheck(data: manifest)
    var bytes = [Library.Item.appletManifest: manifest]
    let prefix = root.path + "/"

    for file in AppletSources.files(in: root) {
      guard file.path.hasPrefix(prefix), Library.Item.canonicalFolder(file).path == file.path else {
        throw ToolFailure("Keep Swift files inside the applet folder.")
      }

      let name = String(file.path.dropFirst(prefix.count))
      let descriptor = Darwin.open(rootPath + "/" + name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
      guard descriptor >= 0 else { throw ArtifactRoutes.fileAccessError(errno) }

      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      var info = stat()
      guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ToolFailure("An applet source must be a regular file.") }

      guard bytes[name] == nil else { throw ToolFailure("Two applet files share the name \(name).") }

      bytes[name] = try handle.readToEnd() ?? Data()
    }

    files = bytes
    hashes = bytes.mapValues(Library.Item.hash)
  }

  func stage(in directory: URL) throws -> [URL] {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    var files: [URL] = []

    for name in self.files.keys.sorted() where name != Library.Item.appletManifest {
      let file = directory.appending(path: name)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try self.files[name]?.write(to: file, options: .withoutOverwriting)
      files.append(file)
    }

    return files
  }
}
