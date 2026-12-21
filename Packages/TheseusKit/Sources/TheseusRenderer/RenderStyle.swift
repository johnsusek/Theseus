import AppKit

/// How a transcript is drawn: as the whole conversation, or in the Activity panel, whose diffs and line counts are smaller.
public enum RenderStyle {
  case conversation, activity

  @MainActor var diffFont: NSFont { self == .activity ? TranscriptStyle.activityDiff : TranscriptStyle.code }
  /// The Activity panel ends long diff lines at the column's edge with an ellipsis instead of wrapping them.
  var truncatesDiffLines: Bool { self == .activity }
  /// The lines an edit added and removed; the Activity panel's sit 2 pt under the file name.
  @MainActor var deltaFont: NSFont { self == .activity ? NSFont.monospacedDigitSystemFont(ofSize: TranscriptStyle.digits.pointSize - 2, weight: .regular) : TranscriptStyle.digits }
  /// Only the Activity panel's images take their size from View > Image Size.
  public var followsImageSize: Bool { self == .activity }
}
