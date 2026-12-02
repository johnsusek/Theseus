import AppKit
import ClaudeEngine
import ImageIO
import UniformTypeIdentifiers

/// A file or image dropped or pasted into a draft, shown as a tile above the text until it is sent.
/// Images and PDFs go to Claude as content; any other file goes as its path.
struct PromptAttachment: Equatable {
  enum Content: Equatable {
    case image(Data, mediaType: String)
    case pdf(Data)
    case path
  }

  var id = UUID()
  /// Nil for an image pasted from the clipboard.
  var url: URL?
  var content: Content

  /// Images the API takes as they are, up to its 5 MB limit.
  private static let sentImageTypes: [UTType] = [.jpeg, .png, .gif, .webP]
  private static let imageLimit = 5 * 1024 * 1024
  /// Big enough for Claude to read a screenshot, small enough to stay under the limit as JPEG.
  private static let scaledEdge = 2048

  var name: String? { url?.lastPathComponent }
  var imageData: Data? {
    guard case .image(let data, _) = content else { return nil }

    return data
  }

  init(url: URL) {
    self.url = url
    let type = UTType(filenameExtension: url.pathExtension)
    content = .path

    if type == .pdf, let data = try? Data(contentsOf: url) {
      content = .pdf(data)
    } else if let type, type.conforms(to: .image), let data = try? Data(contentsOf: url), let image = Self.sendable(data, type: type) {
      content = .image(image.data, mediaType: image.mediaType)
    }
  }

  init?(imageData data: Data, type: UTType) {
    guard let image = Self.sendable(data, type: type) else { return nil }

    content = .image(image.data, mediaType: image.mediaType)
  }

  /// Files, or else an image, on a pasteboard. A paste that also has text (`textWins`) pastes the text instead of the image.
  static func read(from pasteboard: NSPasteboard, textWins: Bool) -> [PromptAttachment] {
    if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
      return urls.map { PromptAttachment(url: $0) }
    }

    if textWins, pasteboard.availableType(from: [.string]) != nil { return [] }

    for type in [UTType.png, .tiff, .jpeg] {
      guard let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)), let attachment = PromptAttachment(imageData: data, type: type) else { continue }

      return [attachment]
    }

    return []
  }

  /// Whether a drag carries anything `read` would attach, checked without reading the data.
  static func canRead(_ pasteboard: NSPasteboard) -> Bool {
    pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) || pasteboard.availableType(from: [.png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier)]) != nil
  }

  /// The image as the API takes it: unchanged when it already fits, otherwise scaled down to JPEG.
  /// TIFF and other types the API does not read are converted to PNG when they fit.
  private static func sendable(_ data: Data, type: UTType) -> (data: Data, mediaType: String)? {
    if sentImageTypes.contains(type), data.count <= imageLimit, let mediaType = type.preferredMIMEType { return (data, mediaType) }

    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }

    if let png = encode(image, as: .png), png.count <= imageLimit { return (png, "image/png") }

    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: scaledEdge, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
    guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options), let jpeg = encode(scaled, as: .jpeg) else { return nil }

    return (jpeg, "image/jpeg")
  }

  private static func encode(_ image: CGImage, as type: UTType) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }

    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }

  /// What a draft and its attachments send: images and PDFs as blocks ahead of the text, other files' paths on the text's first line,
  /// relative to `base` when inside it.
  static func blocks(text: String, attachments: [PromptAttachment], base: URL?) -> [InputBlock] {
    let root = base?.standardizedFileURL.path
    var blocks: [InputBlock] = []
    var paths: [String] = []

    for attachment in attachments {
      switch attachment.content {
      case .image(let data, let mediaType):
        blocks.append(.image(data, mediaType: mediaType))
      case .pdf(let data):
        blocks.append(.document(data, mediaType: "application/pdf"))
      case .path:
        guard let path = attachment.url?.standardizedFileURL.path else { continue }

        guard let root, path.hasPrefix(root + "/") else {
          paths.append(path)
          continue
        }

        paths.append(String(path.dropFirst(root.count + 1)))
      }
    }

    let prompt = ([paths.joined(separator: " ")] + [text]).filter { !$0.isEmpty }.joined(separator: "\n\n")

    if !prompt.isEmpty { blocks.append(.text(prompt)) }

    return blocks
  }
}
