import AppKit

/// How a transcript is drawn: as the whole conversation, or through a lens, whose diffs and line counts are smaller.
public enum RenderStyle {
  case conversation, lens

  @MainActor var diffFont: NSFont { self == .lens ? TranscriptStyle.lensDiff : TranscriptStyle.code }
  /// A lens ends long diff lines at the column's edge with an ellipsis instead of wrapping them.
  var truncatesDiffLines: Bool { self == .lens }
  /// The lines an edit added and removed; a lens's sit 2 pt under the file name.
  @MainActor var deltaFont: NSFont { self == .lens ? NSFont.monospacedDigitSystemFont(ofSize: TranscriptStyle.digits.pointSize - 2, weight: .regular) : TranscriptStyle.digits }
  /// Only a lens's images take their size from View > Image Size.
  public var followsImageSize: Bool { self == .lens }
}
