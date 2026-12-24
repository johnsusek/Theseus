import ClaudeEngine
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// A file, image or long text dropped or pasted into a draft, shown as a tile above the text until it is sent.
/// Images, PDFs and pasted text go to Claude as content; any other file goes as its path.
public struct PromptAttachment: Equatable, Codable, Sendable {
  /// What the attachment sends.
  public enum Content: Equatable, Codable, Sendable {
    /// Image bytes the API takes, with their MIME type.
    case image(Data, mediaType: String)
    /// A PDF's bytes.
    case pdf(Data)
    /// Only the file's path, on the prompt's first line.
    case path
    /// Pasted text, sent as a block of its own.
    case text(String)
  }

  public var id = UUID()
  /// Nil for an image or text pasted from the clipboard.
  public var url: URL?
  /// What goes to Claude.
  public var content: Content

  /// Images the API takes as they are, within its limits.
  private static let sentImageTypes: [UTType] = [.jpeg, .png, .gif, .webP]
  /// The API's 5 MB limit applies to the image as base64, which is a third larger than its bytes.
  private static let imageLimit = 5 * 1024 * 1024 / 4 * 3
  private static let largestEdge = 8000
  /// Big enough for Claude to read a screenshot, small enough to stay under the limit as JPEG.
  private static let scaledEdge = 2048
  /// The API's 32 MB request limit, as base64, and its page limit. A larger PDF goes as its path, for Claude to read in parts.
  private static let pdfLimit = 32 * 1024 * 1024 / 4 * 3
  private static let pdfPageLimit = 100
  /// Pasted text longer than this many characters becomes an attachment rather than text in the draft.
  public static let pastedTextLimit = 1000

  /// The image's bytes; nil for any other content.
  public var imageData: Data? {
    guard case .image(let data, _) = content else { return nil }

    return data
  }

  /// The pasted text; nil for any other content.
  public var pastedText: String? {
    guard case .text(let text) = content else { return nil }

    return text
  }

  /// Reads the file at `url`. An image or PDF within the API's limits goes as content, scaled down to JPEG when too large; anything
  /// else, or a file that does not read, goes as its path.
  public init(url: URL) {
    self.url = url
    let type = UTType(filenameExtension: url.pathExtension)
    content = .path

    guard let type, type == .pdf || type.conforms(to: .image) else { return }

    if type == .pdf {
      let size: Int

      do {
        size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      } catch {
        log.error("Attachment not sized \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return
      }

      guard size <= Self.pdfLimit, let document = CGPDFDocument(url as CFURL), document.numberOfPages <= Self.pdfPageLimit else { return }
    }

    let data: Data

    do {
      data = try Data(contentsOf: url)
    } catch {
      log.error("Attachment not read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return
    }

    if type == .pdf {
      content = .pdf(data)
    } else if let image = Self.sendable(data, type: type) {
      content = .image(image.data, mediaType: image.mediaType)
    }
  }

  /// Files as `init(url:)` reads them, off the main thread, since reading and scaling large images takes seconds.
  @concurrent
  public static func loading(_ urls: [URL]) async -> [PromptAttachment] { urls.map(PromptAttachment.init(url:)) }

  /// A file that goes to Claude as its path whatever its type, such as one an app imported, which Claude reads with its own tools.
  public init(pathOf url: URL) {
    self.url = url
    content = .path
  }

  /// Text pasted from the clipboard.
  public init(pastedText: String) {
    content = .text(pastedText)
  }

  /// An image pasted from the clipboard, converted or scaled to fit the API; nil when it cannot be made to fit.
  public init?(imageData data: Data, type: UTType) {
    guard let image = Self.sendable(data, type: type) else { return nil }

    content = .image(image.data, mediaType: image.mediaType)
  }

  /// The image as the API takes it: unchanged when it already fits, otherwise scaled down to JPEG.
  /// TIFF and other types the API does not read are converted to PNG when they fit.
  private static func sendable(_ data: Data, type: UTType) -> (data: Data, mediaType: String)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }

    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let longest = max(properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
    guard longest > 0 else { return nil }

    if sentImageTypes.contains(type), data.count <= imageLimit, longest <= largestEdge, let mediaType = type.preferredMIMEType { return (data, mediaType) }

    // Re-encoded images take their EXIF orientation into the pixels, since PNG and the copies drop the tag.
    let oriented = { (edge: Int) in
      CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: edge, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    if longest <= largestEdge, let image = oriented(longest), let png = encode(image, as: .png), png.count <= imageLimit { return (png, "image/png") }

    // Halves the size until the JPEG fits, which a busy photo at 2048 px can miss.
    for edge in [scaledEdge, scaledEdge / 2, scaledEdge / 4] {
      if let scaled = oriented(min(edge, longest)), let jpeg = encode(scaled, as: .jpeg), jpeg.count <= imageLimit { return (jpeg, "image/jpeg") }
    }

    return nil
  }

  private static func encode(_ image: CGImage, as type: UTType) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }

    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }

  /// `existing` with `new` after it, leaving out a file already attached or named twice in `new`. Pastes, which have no file, all stay.
  public static func adding(_ new: [PromptAttachment], to existing: [PromptAttachment]) -> [PromptAttachment] {
    var seen = Set(existing.compactMap { $0.url?.standardizedFileURL })

    return existing + new.filter { item in item.url.map { seen.insert($0.standardizedFileURL).inserted } ?? true }
  }

  /// What a draft and its attachments send: images and PDFs as blocks, then pasted text as blocks, then the text, with other files'
  /// paths on its first line.
  public static func blocks(text: String, attachments: [PromptAttachment], base: URL?) -> [InputBlock] {
    let media = attachments.compactMap { attachment -> InputBlock? in
      switch attachment.content {
      case .image(let data, let mediaType): .image(data, mediaType: mediaType)
      case .pdf(let data): .document(data, mediaType: "application/pdf")
      case .path, .text: nil
      }
    }

    let prompt = Self.text(text, paths: paths(of: attachments, base: base))

    return media + attachments.compactMap(\.pastedText).map(InputBlock.text) + (prompt.isEmpty ? [] : [.text(prompt)])
  }

  /// The paths a prompt's first line names its attached files by, relative to `base` when inside it. An image or PDF goes as content and has none.
  public static func paths(of attachments: [PromptAttachment], base: URL?) -> [String] {
    let root = base?.standardizedFileURL.path

    return attachments.compactMap { attachment in
      guard attachment.content == .path, let path = attachment.url?.standardizedFileURL.path else { return nil }

      guard let root, path.hasPrefix(root + "/") else { return path }

      return String(path.dropFirst(root.count + 1))
    }
  }

  /// A prompt's text with attached files' paths on a line of their own ahead of it. A path with a space or quote is quoted, so the paths still split apart.
  public static func text(_ text: String, paths: [String]) -> String {
    let quoted = paths.map { path in path.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) ? "\"\(path.replacingOccurrences(of: "\"", with: "\\\""))\"" : path }
    return ([quoted.joined(separator: " ")] + [text]).filter { !$0.isEmpty }.joined(separator: "\n\n")
  }
}
