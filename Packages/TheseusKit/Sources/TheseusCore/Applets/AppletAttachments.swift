import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The files the person handed an applet, kept as copies in `attachments/` in the applet's folder, each image with a JPEG preview in
/// `.previews/` that Claude reads instead of the original.
public struct AppletAttachments: Sendable {
  /// One attachment as the attachments list shows it.
  public struct Attachment: Equatable, Sendable {
    /// Relative to the applet's folder: `attachments/<name>`. This is what records hold.
    public var path: String
    /// The file's name in `attachments/`.
    public var name: String
    /// When the file was copied in.
    public var added: Date
    /// The file's size in bytes.
    public var bytes: Int
    /// Whether the file has a JPEG preview, so ImageIO read it as an image.
    public var isImage: Bool
    /// No record or data file holds `path` as a string.
    public var isUnused: Bool
  }

  /// The largest file an import copies by default, 500 MB.
  public static let maxBytes = 500 << 20
  /// The long edge of an image's preview, in pixels.
  public static let previewEdge = 1568
  /// The largest long edge a thumbnail may have, in points.
  public static let thumbnailEdge = 1024
  static let folderName = "attachments"
  static let previewsName = ".previews"

  /// The applet's folder.
  public let folder: URL
  let cap: Int

  /// `cap` is the largest file `importFile` copies.
  public init(folder: URL, cap: Int = AppletAttachments.maxBytes) {
    self.folder = folder
    self.cap = cap
  }

  /// The name `name` is kept under: its last path component, with anything but letters, digits, spaces and `.-_()` replaced by an
  /// underscore, no leading dot and at most 100 characters, the extension kept.
  public static func cleaned(_ name: String) -> String {
    let base = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
    let safe = String(base.unicodeScalars.map { scalar in
      CharacterSet.alphanumerics.contains(scalar) || " .-_()".unicodeScalars.contains(scalar) ? Character(scalar) : "_"
    })
    let trimmed = safe.trimmingCharacters(in: .whitespaces).drop { $0 == "." }
    guard !trimmed.isEmpty else { return "attachment" }

    let kept = URL(filePath: String(trimmed)).pathExtension
    guard trimmed.count > 100 else { return String(trimmed) }

    let stem = String(trimmed.dropLast(kept.isEmpty ? 0 : kept.count + 1))
    return String(stem.prefix(max(1, 99 - kept.count))) + (kept.isEmpty ? "" : "." + kept)
  }

  /// Copies what `handle` holds into `attachments/` under the cleaned `name`, with a number before the extension on a clash, and writes
  /// the preview of an image ImageIO can read. A file over the cap is removed again and throws.
  public func importFile(name: String, from handle: FileHandle) throws -> Attachment {
    let directory = try realFolder(Self.folderName, creating: true)
    let (file, written) = try copy(handle, as: Self.cleaned(name), into: directory)
    let isImage = writePreview(of: file)
    return Attachment(path: "\(Self.folderName)/\(file.lastPathComponent)", name: file.lastPathComponent, added: .now, bytes: written, isImage: isImage, isUnused: true)
  }

  /// The attachments, newest first. `data` is the folder's data files by name, as the caller read them; an attachment is unused while
  /// none of their JSON string values equals its path.
  public func list(data: [String: Data]) throws -> [Attachment] {
    let directory = folder.appending(path: Self.folderName, directoryHint: .isDirectory)
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }

    let directoryRoot = try realFolder(Self.folderName, creating: false)
    let used = Self.strings(in: data)
    let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
    let files = try FileManager.default.contentsOfDirectory(at: directoryRoot, includingPropertiesForKeys: keys)

    return try files.compactMap { file in
      let values = try file.resourceValues(forKeys: Set(keys))
      guard values.isRegularFile == true else { return nil }

      let path = "\(Self.folderName)/\(file.lastPathComponent)"
      return Attachment(path: path, name: file.lastPathComponent, added: values.creationDate ?? values.contentModificationDate ?? .distantPast, bytes: values.fileSize ?? 0, isImage: FileManager.default.fileExists(atPath: preview(of: file).path), isUnused: !used.contains(path))
    }.sorted { ($1.added, $0.name) < ($0.added, $1.name) }
  }

  /// JPEG data of the attachment at `path`, at most `size` points on the long edge and never more than 1024.
  public func thumbnail(of path: String, size: Int) throws -> Data {
    let file = try attachment(at: path)
    let previewFile = preview(of: file)
    let source = FileManager.default.fileExists(atPath: previewFile.path) ? previewFile : file

    guard let data = Self.jpeg(of: source, edge: min(max(size, 1), Self.thumbnailEdge)) else { throw ToolFailure("\(path) is not an image") }

    return data
  }

  /// Moves the attachment at `path` and its preview to the Trash.
  public func trash(_ path: String) throws {
    let file = try attachment(at: path)
    let previewFile = preview(of: file)
    try FileManager.default.trashItem(at: file, resultingItemURL: nil)

    if FileManager.default.fileExists(atPath: previewFile.path) { try FileManager.default.trashItem(at: previewFile, resultingItemURL: nil) }
  }

  /// The path in the applet's folder of the preview of the attachment at `path`, which exists only for an image.
  public static func previewPath(of path: String) -> String { "\(previewsName)/\(URL(filePath: path).lastPathComponent).jpg" }

  private func preview(of file: URL) -> URL {
    file.deletingLastPathComponent().deletingLastPathComponent().appending(path: Self.previewsName).appending(path: file.lastPathComponent + ".jpg")
  }

  /// The existing attachment `path` names, which has to be a direct child of `attachments/`.
  private func attachment(at path: String) throws -> URL {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0] == Self.folderName, !parts[1].isEmpty, !parts[1].hasPrefix(".") else { throw ToolFailure("\(path) is not an attachment path") }

    let file = try realFolder(Self.folderName, creating: false).appending(path: String(parts[1]))
    guard FileManager.default.fileExists(atPath: file.path) else { throw ToolFailure("\(path) does not exist") }

    return file
  }

  /// `name` inside the applet's folder, which has to be a folder of its own and not a link.
  private func realFolder(_ name: String, creating: Bool) throws -> URL {
    let url = folder.appending(path: name, directoryHint: .isDirectory)
    var isLink = false

    do {
      isLink = try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
    } catch {
      guard creating else { throw error }
    }

    guard !isLink else { throw ToolFailure("\(name) is a link, not a folder") }

    if creating { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

    return url
  }

  /// Copies `handle` to a new file in `directory`, never replacing one and never through a link, and returns it with its size.
  private func copy(_ handle: FileHandle, as name: String, into directory: URL) throws -> (URL, Int) {
    let base = URL(filePath: name)
    let stem = base.deletingPathExtension().lastPathComponent
    let ext = base.pathExtension
    var number = 1

    while true {
      let candidate = number == 1 ? name : "\(stem) \(number)" + (ext.isEmpty ? "" : "." + ext)
      let file = directory.appending(path: candidate)
      let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)

      if descriptor < 0 {
        guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        number += 1
        continue
      }

      let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)

      do {
        var written = 0

        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
          written += chunk.count
          guard written <= cap else { throw ToolFailure("\(name) is larger than \(cap.formatted(.byteCount(style: .memory)))") }

          try output.write(contentsOf: chunk)
        }

        try output.close()
        return (file, written)
      } catch {
        do { try output.close() } catch { log.error("Attachment \(name, privacy: .public) not closed: \(error.localizedDescription, privacy: .public)") }
        do { try FileManager.default.removeItem(at: file) } catch { log.error("Attachment \(name, privacy: .public) not removed: \(error.localizedDescription, privacy: .public)") }
        throw error
      }
    }
  }

  /// Writes the JPEG preview of `file` when ImageIO reads it as an image, and says whether it did.
  private func writePreview(of file: URL) -> Bool {
    guard let data = Self.jpeg(of: file, edge: Self.previewEdge) else { return false }

    let previews = folder.appending(path: Self.previewsName, directoryHint: .isDirectory)

    do {
      var isLink = false

      do {
        isLink = try previews.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
      } catch CocoaError.fileReadNoSuchFile {}

      guard !isLink else { throw ToolFailure("\(Self.previewsName) is a link, not a folder") }

      try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
      try data.write(to: preview(of: file), options: .atomic)
      return true
    } catch {
      log.error("Preview of \(file.lastPathComponent, privacy: .public) not written: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  /// The image at `url` as JPEG with its long edge at most `edge` pixels, nil when ImageIO cannot read it.
  static func jpeg(of url: URL, edge: Int) -> Data? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }

    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let longEdge = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? edge, properties?[kCGImagePropertyPixelHeight] as? Int ?? edge)
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: min(edge, longEdge)]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }

    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? output as Data : nil
  }

  /// Every string value in the JSON files of `data`.
  static func strings(in data: [String: Data]) -> Set<String> {
    var found = Set<String>()

    func collect(_ value: Any) {
      if let string = value as? String { found.insert(string) }
      if let array = value as? [Any] { array.forEach(collect) }
      if let object = value as? [String: Any] { object.values.forEach(collect) }
    }

    for (name, contents) in data where name.hasSuffix(".json") {
      do {
        collect(try JSONSerialization.jsonObject(with: contents, options: .fragmentsAllowed))
      } catch {
        log.error("\(name, privacy: .public) not read for attachment use: \(error.localizedDescription, privacy: .public)")
      }
    }

    return found
  }
}
