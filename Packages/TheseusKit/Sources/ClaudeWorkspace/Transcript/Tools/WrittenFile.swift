import ClaudeEngine
import Darwin
import Foundation

/// An applet source captured before a tool runs, with the exact bytes its edits should produce.
struct WrittenFile: Sendable {
  let path: String
  let original: Data?
  let expected: Data

  init?(name: String, input: JSONValue, directory: URL) {
    guard name == ToolName.write || name == ToolName.edit || name == ToolName.multiEdit,
          let path = input["file_path"]?.string, let file = Self.url(path, in: directory),
          file.pathComponents.contains("applets"), file.lastPathComponent == "applet.json" || file.pathExtension == "swift" else { return nil }

    self.path = file.path
    let original: Data?

    do {
      original = try Self.read(file)
    } catch POSIXError.ENOENT {
      original = nil
    } catch {
      return nil
    }

    self.original = original

    if name == ToolName.write {
      guard let content = input["content"]?.string, content.utf8.count <= Self.limit else { return nil }

      expected = Data(content.utf8)
      return
    }

    guard var bytes = original, let edits = name == ToolName.edit ? [input] : input["edits"]?.array, !edits.isEmpty else { return nil }

    for edit in edits {
      guard let old = edit["old_string"]?.string, !old.isEmpty, let replacement = edit["new_string"]?.string else { return nil }

      let needle = Data(old.utf8)
      var spans: [Range<Data.Index>] = []
      var start = bytes.startIndex

      while let span = bytes.range(of: needle, in: start..<bytes.endIndex) {
        spans.append(span)
        start = span.upperBound
      }

      guard !spans.isEmpty, spans.count == 1 || edit["replace_all"]?.bool == true,
            replacement.utf8.count <= (Self.limit - bytes.count + spans.count * needle.count) / spans.count else { return nil }

      for span in spans.reversed() { bytes.replaceSubrange(span, with: replacement.utf8) }
    }

    expected = bytes
  }

  /// The file, with a relative path taken from `directory`, the session's. Nil for a relative path in a worktree: the txt server takes
  /// it from the folder it started in, which can be the project's own checkout, so the file here may not be the one Claude saved.
  static func url(_ path: String, in directory: URL) -> URL? {
    guard path.hasPrefix("/") || ClaudePaths.worktree(of: directory) == nil else { return nil }

    return URL(filePath: path, relativeTo: directory).absoluteURL
  }

  private static let limit = 4 << 20

  private static func read(_ file: URL) throws -> Data {
    let descriptor = Darwin.open(file.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { throw POSIXError(.EINVAL) }

    let bytes = try handle.read(upToCount: limit + 1) ?? Data()
    guard bytes.count <= limit else { throw POSIXError(.EFBIG) }

    return bytes
  }

  func verify() -> URL? {
    let file = URL(filePath: path)

    do {
      guard try Self.read(file) == expected else { return nil }

      return file
    } catch {
      return nil
    }
  }
}
