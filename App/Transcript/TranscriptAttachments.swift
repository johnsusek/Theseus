import AppKit
import CryptoKit
import ImageIO
import Quartz
import TheseusCore
import UniformTypeIdentifiers
import TheseusRenderer

/// A view in the transcript whose colors follow whether its window is main.
@MainActor
protocol ActiveAppearing: NSView {
  var isActive: Bool { get set }
}

/// A card's content: it says how tall it is at the column's width.
@MainActor
protocol CardContent: NSView {
  func height(for width: CGFloat) -> CGFloat
}

/// A real view in the text. A card fills the column's width and sets its own height; a mark has a fixed size on the text's line.
final class ViewAttachment: NSTextAttachment {
  private let makeView: @MainActor () -> NSView
  private let size: NSSize?

  /// `size` fixes the view's size, a little under the baseline. Without it the view is a card.
  init(size: NSSize? = nil, makeView: @escaping @MainActor () -> NSView) {
    self.makeView = makeView
    self.size = size
    super.init(data: nil, ofType: nil)
    // An attachment with no image draws a document icon under its view.
    image = NSImage(size: NSSize(width: 1, height: 1))
  }

  /// AppKit can archive the transcript's text. A copy that is unarchived has no view to make, so it decodes to nothing.
  required init?(coder: NSCoder) { nil }

  /// Without a registered provider class for its file type, an attachment reports no view unless told otherwise.
  override var usesTextAttachmentView: Bool { true }

  override func viewProvider(for parentView: NSView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
    let provider = Provider(textAttachment: self, parentView: parentView, textLayoutManager: textContainer?.textLayoutManager, location: location)
    provider.makeView = makeView
    provider.size = size
    provider.tracksTextAttachmentViewBounds = true
    return provider
  }

  /// AppKit asks for the view and its bounds on the main thread, during layout, through methods it does not mark as such.
  private final class Provider: NSTextAttachmentViewProvider {
    var makeView: @MainActor () -> NSView = { NSView() }
    var size: NSSize?

    override func loadView() {
      let make = makeView
      view = MainActor.assumeIsolated { Unchecked(value: make()) }.value
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
      if let size { return CGRect(x: 0, y: -3, width: size.width, height: size.height) }

      let width = proposedLineFragment.width - position.x
      let card = Unchecked(value: view)
      return CGRect(x: 0, y: 0, width: width, height: MainActor.assumeIsolated { (card.value as? any CardContent)?.height(for: width) ?? 0 })
    }
  }
}

/// Carries a value AppKit hands over on the main thread across an isolation check the compiler cannot see through.
private struct Unchecked<Value>: @unchecked Sendable {
  let value: Value
}

/// The moving ellipsis on a running tool call or turn.
final class StatusMarkView: NSImageView, ActiveAppearing {
  var isActive: Bool {
    didSet { contentTintColor = isActive ? .systemOrange : .secondaryLabelColor }
  }

  init(isActive: Bool) {
    self.isActive = isActive
    super.init(frame: .zero)
    image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Running")?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
    imageScaling = .scaleNone
    contentTintColor = isActive ? .systemOrange : .secondaryLabelColor
    toolTip = "Running"

    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { addSymbolEffect(.variableColor.iterative, options: .repeating) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("StatusMarkView is built in code") }
}

/// The running turn's timer, which counts up by itself so the transcript's text does not change every second.
/// Heading a group, it draws the group's chevron after its text, which changes width.
final class ClockView: NSTextField {
  static var font: NSFont { TranscriptStyle.digits }
  /// Room for "10h 59m" and a chevron, so the view keeps its size as the time grows.
  static var size: NSSize { NSSize(width: ceil(NSAttributedString(string: "10h 59m  ", attributes: [.font: font]).size().width) + 14, height: ceil(font.ascender - font.descender) - 1) }

  private let since: Date
  private let chevron: Bool?
  private var ticker: Task<Void, Never>?

  init(since: Date, chevron: Bool?) {
    self.since = since
    self.chevron = chevron
    super.init(frame: .zero)
    isEditable = false
    isSelectable = false
    isBordered = false
    drawsBackground = false
    textColor = .secondaryLabelColor
    setAccessibilityLabel("Elapsed")
    tick()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ClockView is built in code") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    ticker?.cancel()
    ticker = window == nil ? nil : everySecond(self) { $0.tick() }
  }

  /// A click goes to the transcript, which opens or closes the group.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func tick() {
    let text = NSMutableAttributedString(string: elapsedText(max(Int(Date.now.timeIntervalSince(since)), 0)), attributes: [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor])

    if let chevron {
      text.append(NSAttributedString(string: "  ", attributes: [.font: Self.font]))
      text.append(TranscriptStyle.symbol(chevron ? "chevron.down" : "chevron.right", pointSize: 9, weight: .semibold))
    }

    attributedStringValue = text
  }
}

/// An image a tool call returned or a prompt holds, cropped to fill a small rounded frame, which shows the image larger when clicked.
final class ThumbnailView: NSView {
  private let onClick: () -> Void

  init(_ thumbnail: Thumbnail, size: NSSize, onClick: @escaping () -> Void) {
    self.onClick = onClick
    super.init(frame: NSRect(origin: .zero, size: size))
    wantsLayer = true
    layer?.cornerRadius = 4
    layer?.masksToBounds = true
    layer?.borderWidth = 0.5
    layer?.contentsGravity = .resizeAspectFill
    layer?.contents = thumbnail.image(fitting: size)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ThumbnailView is built in code") }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() { layer?.borderColor = NSColor.separatorColor.cgColor }

  override func mouseDown(with event: NSEvent) { onClick() }
}

extension Thumbnail {
  /// The image's data as a file Quick Look and the Viewer can open, written once per image to the temporary folder and called `name`
  /// when given one.
  func previewURL(named name: String?) -> URL? {
    let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
    // Ids restart in every conversation, so the folder is named for the content.
    let hash = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    let folder = FileManager.default.temporaryDirectory.appending(path: "Transcript Images").appending(path: hash)
    let stem = (name ?? hash).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    let url = folder.appending(path: stem).appendingPathExtension(type?.preferredFilenameExtension ?? "png")

    if FileManager.default.fileExists(atPath: url.path) { return url }

    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: url)
      return url
    } catch {
      log.error("Could not write the transcript image \(id, privacy: .public): \(error, privacy: .public)")
      return nil
    }
  }
}

/// An image as a Quick Look item. Its file is written when the panel first asks where it is, so a list of every image costs nothing until one shows.
final class ImagePreview: NSObject, QLPreviewItem {
  let thumbnail: Thumbnail
  let name: String?
  /// Nil when the file could not be written.
  lazy var previewItemURL: URL? = thumbnail.previewURL(named: name)

  init(_ thumbnail: Thumbnail, name: String? = nil) {
    self.thumbnail = thumbnail
    self.name = name
  }
}

/// An image SendUserFile showed the user, at half its pixel size, fit to at most 520 x 400 points. A click opens Quick Look.
final class SentImageView: NSView {
  private static let sizes = NSCache<NSString, NSValue>()
  private let path: String
  private let open: (String) -> Void

  /// The size the image draws at, or a line's size for a file that cannot be read.
  static func size(of image: SentFile, columnWidth: CGFloat) -> NSSize {
    // Keyed by the file's modification date too, so a file written again is measured again.
    var modified = 0.0

    do {
      modified = (try FileManager.default.attributesOfItem(atPath: image.path)[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      log.error("Could not read the sent image's date \(image.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }

    let key = "\(image.path) \(modified)" as NSString
    let pixels = sizes.object(forKey: key)?.sizeValue ?? {
      let properties = CGImageSourceCreateWithURL(URL(filePath: image.path) as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
      let size = NSSize(width: properties?[kCGImagePropertyPixelWidth] as? CGFloat ?? 0, height: properties?[kCGImagePropertyPixelHeight] as? CGFloat ?? 0)
      sizes.setObject(NSValue(size: size), forKey: key)
      return size
    }()
    guard pixels.width > 0, pixels.height > 0 else { return NSSize(width: min(columnWidth, 520), height: 20) }

    let scale = min(1, min(columnWidth, 520) / (pixels.width / 2), 400 / (pixels.height / 2))
    return NSSize(width: floor(pixels.width / 2 * scale), height: floor(pixels.height / 2 * scale))
  }

  init(_ image: SentFile, size: NSSize, open: @escaping (String) -> Void) {
    path = image.path
    self.open = open
    super.init(frame: NSRect(origin: .zero, size: size))
    toolTip = image.path

    guard let picture = NSImage(contentsOfFile: image.path) else {
      log.error("Could not read the sent image \(image.path, privacy: .public)")
      let label = NSTextField(labelWithString: "Missing image: \(URL(filePath: image.path).lastPathComponent)")
      label.font = TranscriptStyle.callout
      label.textColor = .systemRed
      label.frame = bounds
      addSubview(label)
      return
    }

    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.masksToBounds = true
    layer?.borderWidth = 0.5
    layer?.contentsGravity = .resizeAspect
    layer?.contents = picture
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SentImageView is built in code") }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() { layer?.borderColor = NSColor.separatorColor.cgColor }

  override func mouseDown(with event: NSEvent) { open(path) }
}
