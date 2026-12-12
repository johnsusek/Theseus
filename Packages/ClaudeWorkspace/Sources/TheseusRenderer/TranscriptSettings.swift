import AppKit

/// The transcript's body text size every window draws, kept in UserDefaults and changed from View > Font Size. Views observe `size`;
/// the fonts made from it are not observed, so rendering text does not tie a caller to this object.
@MainActor @Observable
public final class TranscriptSettings {
  public static let shared = TranscriptSettings()
  public static let defaultSize = 15.0
  private static let key = "TranscriptFontSize"
  private static let sizes = 11.0...24.0
  /// A line's height as a multiple of the font size, as CSS's line-height.
  private static let lineHeight = 1.4

  public var size = UserDefaults.standard.object(forKey: key) as? Double ?? defaultSize {
    didSet {
      UserDefaults.standard.set(size, forKey: Self.key)
      derive()
    }
  }

  @ObservationIgnored private(set) var font = NSFont.systemFont(ofSize: defaultSize)
  @ObservationIgnored private(set) var digits = NSFont.monospacedDigitSystemFont(ofSize: defaultSize, weight: .regular)
  /// The space between lines that gives them `lineHeight`.
  @ObservationIgnored private(set) var lineSpacing = 0.0

  private init() { derive() }

  public func step(by points: Double) { size = min(max(size + points, Self.sizes.lowerBound), Self.sizes.upperBound) }

  private func derive() {
    font = NSFont.systemFont(ofSize: size)
    digits = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
    lineSpacing = max(0, (size * Self.lineHeight - (font.ascender - font.descender + font.leading)).rounded())
  }
}
