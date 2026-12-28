import Foundation
import UniformTypeIdentifiers

extension PickedFile {
  /// The most bytes one pick or drop hands an applet.
  package static let limit = 32 << 20

  /// Reads the files the user picked or dropped, or throws when together they pass `limit`. A symlink is refused, since the file it leads
  /// to is not the one the user sees.
  @concurrent package static func read(_ urls: [URL], limit: Int = Self.limit) async throws -> [PickedFile] {
    var remaining = limit

    return try urls.map { url in
      let data = try readBytes(url, limit: remaining, tooLarge: ToolFailure(String(localized: .appletFilesTooLarge)))

      remaining -= data.count
      return PickedFile(name: url.lastPathComponent, type: try url.resourceValues(forKeys: [.contentTypeKey]).contentType ?? .data, data: data)
    }
  }

  static func readBytes(_ url: URL, limit: Int, tooLarge: ToolFailure) throws -> Data {
    let notAFile = ToolFailure(String(localized: .appletFilesNotAFile(name: url.lastPathComponent)))
    // The open itself refuses a link, and the kind and size are read from what was opened, so a file swapped after a check cannot
    // pass. A pipe opened without blocking is refused below.
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    let failure = errno
    guard descriptor >= 0 else { throw failure == ELOOP ? notAFile : POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
    defer { close(handle, url) }

    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw notAFile }
    guard status.st_size <= limit else { throw tooLarge }

    // One byte past what is left tells a file that grew since without reading all of it.
    let data = try handle.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else { throw tooLarge }

    return data
  }

  private static func close(_ handle: FileHandle, _ url: URL) {
    do {
      try handle.close()
    } catch {
      log.error("Could not close \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }
}
