import AppKit
import CryptoKit
import ImageIO
import Quartz
import TheseusCore
import UniformTypeIdentifiers
import TheseusRenderer
import TheseusUI

/// A card's content: it says how wide it is in the column, and how tall at that width.
@MainActor
protocol CardContent: NSView {
  func width(in column: CGFloat) -> CGFloat
  func height(for width: CGFloat) -> CGFloat
}

extension CardContent {
  func width(in column: CGFloat) -> CGFloat { column }
}

/// A real view in the text. A card fills the column's width, or as much of it as it says, and sets its own height; a mark has a
/// fixed size on the text's line.
final class ViewAttachment: NSTextAttachment {
  private let makeView: @MainActor () -> NSView
  private let size: NSSize?
  private let descent: CGFloat

  /// `size` fixes the view's size, and `descent` how far it reaches under the baseline. Without a size the view is a card.
  init(size: NSSize? = nil, descent: CGFloat = 3, makeView: @escaping @MainActor () -> NSView) {
    self.makeView = makeView
    self.size = size
    self.descent = descent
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
    provider.descent = descent
    provider.tracksTextAttachmentViewBounds = true
    return provider
  }

  /// AppKit asks for the view and its bounds on the main thread, during layout, through methods it does not mark as such.
  private final class Provider: NSTextAttachmentViewProvider {
    var makeView: @MainActor () -> NSView = { NSView() }
    var size: NSSize?
    var descent: CGFloat = 0

    override func loadView() {
      let make = makeView
      view = MainActor.assumeIsolated { Unchecked(value: make()) }.value
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
      if let size { return CGRect(x: 0, y: -descent, width: size.width, height: size.height) }

      let column = proposedLineFragment.width - position.x
      let card = Unchecked(value: view)
      return MainActor.assumeIsolated {
        guard let content = card.value as? any CardContent else { return CGRect(x: 0, y: 0, width: column, height: 0) }

        let width = content.width(in: column)
        return CGRect(x: 0, y: 0, width: width, height: content.height(for: width))
      }
    }
  }
}

/// Carries a value AppKit hands over on the main thread across an isolation check the compiler cannot see through.
private struct Unchecked<Value>: @unchecked Sendable {
  let value: Value
}

/// The running marks, orange like a running call's: an ellipsis on the turn, which sweeps every two seconds while only background agents
/// run, braces on a tool call and a spinner on a subagent.
extension RunningMark {
  var mark: Mark {
    let label = StatusMark.running.title

    switch self {
    case .turn: return Mark(symbol: "ellipsis", tint: .systemOrange, motion: .continuous, label: label)
    case .agentsTurn: return Mark(symbol: "ellipsis", tint: .systemOrange, motion: .periodic, label: label)
    case .tool: return Mark(symbol: "ellipsis.curlybraces", tint: .systemOrange, motion: .continuous, label: label)
    case .agent: return Mark(symbol: "progress.indicator", tint: .systemOrange, motion: .continuous, label: label)
    }
  }
}

/// The running turn's timer, which counts up by itself so the transcript's text does not change every second.
/// Heading a group, it draws the group's chevron after its text, which changes width.
final class ClockView: NSTextField {
  static var font: NSFont { TranscriptStyle.digits }
  /// Room for "10h 59m" and a chevron, so the view keeps its size as the time grows.
  static var size: NSSize { NSSize(width: ceil(NSAttributedString(string: "10h 59m  ", attributes: [.font: font]).size().width) + 14, height: ceil(font.ascender - font.descender) - 1) }
  /// How far the view reaches under its text's baseline. A text field draws its first baseline the rounded ascender below its top.
  static var descent: CGFloat { size.height - font.ascender.rounded() }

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
    setAccessibilityLabel(String(localized: .transcriptElapsed))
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
final class ThumbnailView: RoundedFrame {
  private let onClick: () -> Void

  init(_ thumbnail: Thumbnail, size: NSSize, onClick: @escaping () -> Void) {
    self.onClick = onClick
    super.init(corner: .chip, frame: NSRect(origin: .zero, size: size))
    layer?.contentsGravity = .resizeAspectFill
    layer?.contents = thumbnail.image(fitting: size)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ThumbnailView is built in code") }

  override func mouseDown(with event: NSEvent) { onClick() }
}

extension Thumbnail {
  /// The image's data as a file Quick Look can open, written once per image to the temporary folder.
  var previewURL: URL? {
    let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
    // Ids restart in every conversation, so the folder is named for the content.
    let hash = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    let folder = FileManager.default.temporaryDirectory.appending(path: "Transcript Images").appending(path: hash)
    let url = folder.appending(path: hash).appendingPathExtension(type?.preferredFilenameExtension ?? "png")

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
  /// Nil when the file could not be written.
  lazy var previewItemURL: URL? = thumbnail.previewURL

  init(_ thumbnail: Thumbnail) { self.thumbnail = thumbnail }
}

/// An image SendUserFile showed the user, at half its pixel size, fit to at most 520 x 400 points. A click opens Quick Look.
final class SentImageView: RoundedFrame {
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
    super.init(corner: .tile, frame: NSRect(origin: .zero, size: size))
    toolTip = displayPath(image.path, abbreviated: false)

    guard let picture = NSImage(contentsOfFile: image.path) else {
      log.error("Could not read the sent image \(image.path, privacy: .public)")
      let label = NSTextField(labelWithString: String(localized: .transcriptMissingImage(name: URL(filePath: image.path).lastPathComponent)))
      label.font = TranscriptStyle.callout
      label.textColor = .systemRed
      label.frame = bounds
      addSubview(label)
      layer?.cornerRadius = 0
      layer?.borderWidth = 0
      return
    }

    layer?.contentsGravity = .resizeAspect
    layer?.contents = picture
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SentImageView is built in code") }

  override func mouseDown(with event: NSEvent) { open(path) }
}
