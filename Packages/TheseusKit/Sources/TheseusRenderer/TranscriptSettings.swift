import AppKit
import TheseusStorage

/// The transcript's body text size and the Activity panel's image size every window draws, kept in UserDefaults and changed from the View menu.
/// Views observe `size` and `imageSize`; the fonts made from them are not observed, so rendering text does not tie a caller to this object.
@MainActor @Observable
public final class TranscriptSettings {
  /// The settings every window shares.
  public static let shared = TranscriptSettings()
  /// The body text size in points before the user changes it.
  public static let defaultSize = 15.0
  /// The longest side of an Activity panel image at each step of View > Image Size, each about 1.4 times the last. One more step
  /// past these fills the panel's width.
  static let tileSides: [CGFloat] = [64, 90, 128, 180, 256]
  /// The steps of View > Image Size; the last one fills the panel's width.
  public static let imageSizes = 0...tileSides.count
  /// The image size step before the user changes it.
  public static let defaultImageSize = 2
  private static let sizes = 11.0...24.0
  /// A line's height as a multiple of the font size, as CSS's line-height.
  private static let lineHeight = 1.4

  /// The body text size in points, saved to UserDefaults when set.
  public var size = AppSettings.shared.read(.transcriptFontSize) ?? defaultSize {
    didSet {
      AppSettings.shared.write(size, .transcriptFontSize)
      derive()
    }
  }

  /// The Activity panel's image size, a step in `imageSizes`, saved to UserDefaults when set.
  public var imageSize = AppSettings.shared.read(.activityImageSize) ?? defaultImageSize {
    didSet { AppSettings.shared.write(imageSize, .activityImageSize) }
  }

  @ObservationIgnored private(set) var font = NSFont.systemFont(ofSize: defaultSize)
  @ObservationIgnored private(set) var digits = NSFont.monospacedDigitSystemFont(ofSize: defaultSize, weight: .regular)
  /// The space between lines that gives them `lineHeight`.
  @ObservationIgnored private(set) var lineSpacing = 0.0

  private init() { derive() }

  /// Changes the text size by `points`, kept between 11 and 24.
  public func step(by points: Double) { size = min(max(size + points, Self.sizes.lowerBound), Self.sizes.upperBound) }

  /// Moves the image size by `steps`, kept within `imageSizes`.
  public func stepImages(by steps: Int) { imageSize = min(max(imageSize + steps, Self.imageSizes.lowerBound), Self.imageSizes.upperBound) }

  private func derive() {
    font = NSFont.systemFont(ofSize: size)
    digits = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
    lineSpacing = max(0, (size * Self.lineHeight - (font.ascender - font.descender + font.leading)).rounded())
  }
}
