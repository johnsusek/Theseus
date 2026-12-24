import AppKit
import ImageIO
import TheseusCore

public extension NSAttributedString.Key {
  /// A `DecorationValue`, on a paragraph the layout draws something behind.
  static let decoration = NSAttributedString.Key("Theseus.decoration")
  /// The id a click on the paragraph opens or closes.
  static let toggle = NSAttributedString.Key("Theseus.toggle")
  /// The width of a prompt's widest line, which sets where its bubble starts.
  static let bubbleWidth = NSAttributedString.Key("Theseus.bubbleWidth")
  /// On text laid out for the column's width, such as a table's rows, which is rendered again when the width changes.
  static let fitsColumn = NSAttributedString.Key("Theseus.fitsColumn")
  /// The text a copy puts on the pasteboard in place of the run's own: a table row's cells, unwrapped and tab-separated.
  static let copyText = NSAttributedString.Key("Theseus.copyText")
  /// On an inline code span, which the layout draws on a rounded chip.
  static let inlineCode = NSAttributedString.Key("Theseus.inlineCode")
  /// A `CodeBlockValue`, on each line of a code block that shows Copy and Run while the pointer is on it.
  static let codeBlock = NSAttributedString.Key("Theseus.codeBlock")
}

/// What the layout draws behind one paragraph: a slice of a bubble, code block or diff, a group's border, quote bars, a rule.
public struct Decoration: Hashable, Sendable, Codable {
  /// A decoration that draws nothing.
  public static let empty = Decoration()

  /// The corner radii every rounded shape in the transcript picks from: chips and diff lines, tiles and code blocks, cards and bubbles.
  public enum Corner: CGFloat, Sendable {
    case chip = 4, tile = 8, card = 12
  }

  /// The rounded shape behind a paragraph: a prompt's bubble, a code block, or a diff's added or removed line.
  public enum Fill: Hashable, Sendable, Codable {
    case bubble, code, added, removed

    /// The corner radius of the fill, in points.
    public var radius: CGFloat {
      switch self {
      case .bubble: Corner.card.rawValue
      case .code: Corner.tile.rawValue
      case .added, .removed: Corner.chip.rawValue
      }
    }

    /// How far the fill reaches above the first line and below the last.
    public var padding: CGFloat {
      switch self {
      case .bubble: 12
      case .code: 12
      case .added, .removed: 1
      }
    }
  }

  /// A paragraph's place in a group's border, which the layout draws around the group's paragraphs.
  public struct Box: Hashable, Sendable, Codable {
    /// The paragraph opens the group, so the border's top edge runs above it.
    public internal(set) var isFirst = false
    /// The paragraph ends the group, so the border's bottom edge runs below it.
    public internal(set) var isLast = false
    /// Space kept clear above the border, on the first paragraph.
    public internal(set) var topGap: CGFloat = 0
    /// A line divides the paragraph from the row above it in the group.
    public internal(set) var hasDivider = false
  }

  /// A horizontal line drawn with a paragraph: under a table row (`below`), through a thematic break (`middle`), or over a
  /// heading (`above`).
  public enum Rule: Hashable, Sendable, Codable {
    /// `above` sits midway through the paragraph's spacing before, and is left out at the top of the text.
    case below, middle, above
  }

  /// A bubble leaves at least `bubbleLead` of the column free on its left, and pads its text by `bubbleInset`.
  static let bubbleLead = 80.0
  /// How far a prompt bubble pads its text, in points.
  public static let bubbleInset = 16.0
  /// Rows and their detail sit this far inside a group's border.
  public static let boxInset = 12.0
  /// Space between a group's border and the rows inside it, above and below.
  public static let boxPadding = 8.0
  /// How far an inline code chip reaches past its text on each side.
  public static let chipPadding = 4.0
  /// A code block's text sits this far inside its border.
  public static let codeInset = 16.0

  /// The shape filled behind the paragraph, nil for none.
  public internal(set) var fill: Fill?
  /// The fill's left edge in the column, and how far its right edge stops short of the column's. A bubble starts at its text instead.
  public internal(set) var left: CGFloat = 0
  public internal(set) var right: CGFloat = 0
  /// The fill's top corners are rounded, on the first paragraph of its shape.
  public internal(set) var roundsTop = false
  /// The fill's bottom corners are rounded, on the last paragraph of its shape.
  public internal(set) var roundsBottom = false
  /// The paragraph's place in a group's border, nil outside a group.
  public internal(set) var box: Box?
  /// The left edge of each block quote bar the paragraph sits in, one per level of nesting.
  public internal(set) var quoteBars: [CGFloat] = []
  /// The horizontal line drawn with the paragraph, nil for none.
  public internal(set) var rule: Rule?
  /// An SF Symbol drawn at the right end of a code block's first line, such as a command output's terminal.
  public internal(set) var symbol: String?

  /// A gray SF Symbol the size of a code block's text.
  public static func image(_ symbol: String) -> NSImage? {
    let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular).applying(NSImage.SymbolConfiguration(hierarchicalColor: .secondaryLabelColor))
    return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
  }
}

/// A `Decoration` as an attribute value. AppKit archives attributed text for Look Up, Share and Services,
/// and a bare Swift struct in it makes the archiver throw.
public final class DecorationValue: NSObject, NSSecureCoding {
  public static var supportsSecureCoding: Bool { true }
  public let decoration: Decoration

  init(_ decoration: Decoration) {
    self.decoration = decoration
  }

  public init?(coder: NSCoder) {
    guard let data = coder.decodeObject(of: NSData.self, forKey: "decoration") else { return nil }

    do {
      decoration = try JSONDecoder().decode(Decoration.self, from: data as Data)
    } catch {
      log.error("Decoration not decoded: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  public func encode(with coder: NSCoder) {
    do {
      coder.encode(try JSONEncoder().encode(decoration), forKey: "decoration")
    } catch {
      log.error("Decoration not encoded: \(error.localizedDescription, privacy: .public)")
    }
  }

  public override var hash: Int { decoration.hashValue }

  public override func isEqual(_ object: Any?) -> Bool { (object as? DecorationValue)?.decoration == decoration }
}

/// A code block's code and language as an attribute value, an object for the same reason as `DecorationValue`.
public final class CodeBlockValue: NSObject, NSSecureCoding {
  public static var supportsSecureCoding: Bool { true }
  public let code: String
  public let language: String?

  init(code: String, language: String?) {
    self.code = code
    self.language = language
  }

  public init?(coder: NSCoder) {
    guard let code = coder.decodeObject(of: NSString.self, forKey: "code") else { return nil }

    self.code = code as String
    language = coder.decodeObject(of: NSString.self, forKey: "language") as String?
  }

  public func encode(with coder: NSCoder) {
    coder.encode(code, forKey: "code")
    coder.encode(language, forKey: "language")
  }

  public override var hash: Int { code.hashValue ^ (language?.hashValue ?? 0) }

  public override func isEqual(_ object: Any?) -> Bool { (object as? CodeBlockValue).map { $0.code == code && $0.language == language } ?? false }
}

/// One paragraph of an element. `base` also styles the newline that ends it, which an empty line needs to keep its decoration.
struct Paragraph {
  var content: NSAttributedString
  var base: [NSAttributedString.Key: Any]

  var style: NSMutableParagraphStyle {
    get { (base[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle() }
    set { base[.paragraphStyle] = newValue }
  }

  var decoration: Decoration {
    get { (base[.decoration] as? DecorationValue)?.decoration ?? .empty }
    set { base[.decoration] = DecorationValue(newValue) }
  }

  mutating func restyle(_ change: (NSMutableParagraphStyle) -> Void) {
    let copy = style
    change(copy)
    style = copy
  }
}

extension [Paragraph] {
  /// The paragraphs as one string, each but the last ended by a newline. `terminated` ends the last one too.
  func joined(terminated: Bool) -> NSAttributedString {
    let result = NSMutableAttributedString()

    for (index, paragraph) in enumerated() {
      let start = result.length
      result.append(paragraph.content)

      if index < count - 1 || terminated { result.append(NSAttributedString(string: "\n")) }

      let range = NSRange(location: start, length: result.length - start)

      // The content's own attributes win over the paragraph's.
      for (key, value) in paragraph.base {
        result.enumerateAttribute(key, in: range) { existing, subrange, _ in
          if existing == nil { result.addAttribute(key, value: value, range: subrange) }
        }
      }
    }

    return result
  }
}

/// The fonts, sizes and paragraph styles the transcript's text is set in.
@MainActor
public enum TranscriptStyle {
  /// The widest the transcript's column gets, in points.
  public static let columnWidth = 920.0
  /// The space kept on each side of the column, in points.
  public static let columnMargin = 20.0
  /// The body font, at the size the View menu sets.
  public static var font: NSFont { TranscriptSettings.shared.font }
  /// The body font with monospaced digits, for times and counts.
  public static var digits: NSFont { TranscriptSettings.shared.digits }
  /// The space between the lines of a body paragraph.
  static var lineSpacing: CGFloat { TranscriptSettings.shared.lineSpacing }
  /// The 12 pt system font of the transcript's small text.
  public static let callout = NSFont.systemFont(ofSize: 12)
  /// An image a tool call returned, at the right edge of its row in the conversation.
  static let thumbnailSize = NSSize(width: 34, height: 20)
  /// An image a tool call returned, in the Activity panel's grid: its longest side at View > Image Size's step, no larger than its
  /// points and no wider than `width`. The last step fills `width`, no taller than `tallestTile`.
  public static func tileSize(_ thumbnail: Thumbnail, width: CGFloat) -> NSSize {
    let sides = TranscriptSettings.tileSides
    let step = TranscriptSettings.shared.imageSize
    let fills = step >= sides.count
    let side = fills ? width : sides[step]
    guard let pixels = thumbnail.pixelSize, pixels.width > 0, pixels.height > 0 else { return NSSize(width: side, height: fills ? tallestTile : side) }

    let scale = fills ? min(width / pixels.width, tallestTile / pixels.height) : min(side / max(pixels.width, pixels.height), 0.5, width / pixels.width)
    return NSSize(width: (pixels.width * scale).rounded(), height: (pixels.height * scale).rounded())
  }
  /// How tall an Activity panel image gets at View > Image Size's last step.
  static let tallestTile = 600.0
  /// An image pasted into a prompt, above its bubble: 64 points high, and as wide as its shape allows between 64 and 160 points.
  public static func promptImageSize(_ thumbnail: Thumbnail) -> NSSize {
    guard let image = thumbnail.image, image.height > 0 else { return NSSize(width: 64, height: 64) }

    let width = (CGFloat(image.width) / CGFloat(image.height) * 64).rounded()
    return NSSize(width: min(max(width, 64), 160), height: 64)
  }
  /// A file attached to a prompt, as the tile the prompt field showed.
  public static let promptFileSide = 56.0
  /// `callout` with monospaced digits.
  public static let calloutDigits = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
  /// The font of code blocks and diffs in the conversation.
  public static let code = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
  /// A diff's text in the Activity panel.
  public static let activityDiff = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  /// Whether a code block offers Run beside Copy.
  public static func isShell(_ language: String?) -> Bool { ["bash", "sh", "zsh", "shell", "console"].contains(language?.lowercased() ?? "") }
  /// How wide a code block's buttons are: Copy, and Run for a shell block.
  public static func codeButtonsWidth(language: String?) -> CGFloat { isShell(language) ? 44 : 22 }
  /// The space between a code block's lines, in points.
  public static let codeLineSpacing = 3.0
  private static var symbols: [String: NSTextAttachment] = [:]

  /// A paragraph style with spacing `before` and `after`, both edges of its lines indented by `indent` from the left and `tail`
  /// from the right, and `lineSpacing` between lines.
  public static func paragraph(before: CGFloat = 0, after: CGFloat = 0, indent: CGFloat = 0, tail: CGFloat = 0, lineSpacing: CGFloat = 0) -> NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.paragraphSpacingBefore = before
    style.paragraphSpacing = after
    style.headIndent = indent
    style.firstLineHeadIndent = indent
    style.tailIndent = -tail
    style.lineSpacing = lineSpacing
    return style
  }

  static func text(_ string: String, font: NSFont = font, color: NSColor = .labelColor) -> NSAttributedString {
    NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
  }

  /// An SF Symbol set in a line of `font`, gray unless given a color. The attachment is shared, so re-rendered text compares equal to what
  /// the view holds.
  public static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, in font: NSFont = font, color: NSColor = .secondaryLabelColor) -> NSAttributedString {
    let key = "\(name) \(pointSize) \(weight.rawValue) \(font.fontName) \(font.pointSize) \(color)"

    if let attachment = symbols[key] { return NSAttributedString(attachment: attachment) }

    let attachment = NSTextAttachment()
    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight).applying(NSImage.SymbolConfiguration(hierarchicalColor: color))

    if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
      attachment.image = image
      attachment.bounds = CGRect(x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height)
    } else {
      log.error("No SF Symbol named \(name)")
    }

    symbols[key] = attachment
    return NSAttributedString(attachment: attachment)
  }

  /// Where a bubble's text starts: far enough right that its widest line ends at the column's edge, but never inside the lead.
  public static func bubbleIndent(textWidth: CGFloat, columnWidth: CGFloat) -> CGFloat {
    max(Decoration.bubbleLead + Decoration.bubbleInset, columnWidth - Decoration.bubbleInset - ceil(textWidth) - 1)
  }
}

/// "+18 -4" in green and red, or "+0" for a change with no lines, such as a new empty file.
@MainActor
func lineDeltaText(added: Int, removed: Int, font: NSFont) -> NSAttributedString {
  let result = NSMutableAttributedString()

  if added > 0 || removed == 0 { result.append(NSAttributedString(string: "+\(added)", attributes: [.font: font, .foregroundColor: NSColor.systemGreen])) }

  if added > 0, removed > 0 { result.append(NSAttributedString(string: " ", attributes: [.font: font])) }

  if removed > 0 { result.append(NSAttributedString(string: "-\(removed)", attributes: [.font: font, .foregroundColor: NSColor.systemRed])) }

  return result
}

/// A decoded thumbnail and the bytes it came from.
private final class DecodedThumbnail {
  let data: Data
  let image: CGImage

  init(data: Data, image: CGImage) {
    self.data = data
    self.image = image
  }
}

/// Thumbnails decoded once per image and resolution. Ids repeat across sessions and after a rewind, so a hit counts
/// only when its bytes match.
@MainActor private let decodedThumbnails = NSCache<NSString, DecodedThumbnail>()

extension Thumbnail {
  /// The image decoded at most 320 pixels on its long side, nil when it does not decode.
  @MainActor public var image: CGImage? { image(maxPixels: 320) }

  /// The image's full size in pixels, read from its header without decoding it.
  public var pixelSize: CGSize? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any], let width = properties[kCGImagePropertyPixelWidth] as? CGFloat, let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }

    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
  }

  /// The image decoded to fill a frame of `points`, at 320 pixels for a small frame and up to 2560 for a large one.
  @MainActor public func image(fitting points: NSSize) -> CGImage? { image(maxPixels: max(points.width, points.height) * 2 <= 320 ? 320 : 2560) }

  /// The image decoded at its full size, for a card that shows it across its width however tall it is.
  @MainActor public var fullSizeImage: CGImage? { pixelSize.flatMap { image(maxPixels: Int(max($0.width, $0.height))) } }

  @MainActor private func image(maxPixels: Int) -> CGImage? {
    let key = "\(id)@\(maxPixels)" as NSString
    if let decoded = decodedThumbnails.object(forKey: key), decoded.data == data { return decoded.image }

    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
      log.error("Could not decode the image of \(id, privacy: .public)")
      return nil
    }

    decodedThumbnails.setObject(DecodedThumbnail(data: data, image: image), forKey: key)
    return image
  }
}

extension NSMutableAttributedString {
  /// Kerning after the character at `location` makes room for an inline chip's padding on that side.
  func padChip(after location: Int) {
    guard location >= 0 else { return }

    addAttribute(.kern, value: Decoration.chipPadding, range: NSRange(location: location, length: 1))
  }
}
