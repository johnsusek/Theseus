import AppKit

/// The bookmark symbol at the end of a bookmarked thing's sidebar row. Hidden, it takes no width.
final class BookmarkBadge: NSImageView {
  private lazy var width = widthAnchor.constraint(equalToConstant: 0)

  init() {
    super.init(frame: .zero)
    image = NSImage(systemSymbolName: "bookmark.fill", accessibilityDescription: String(localized: .bookmarkBadge))
    symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
    contentTintColor = .tertiaryLabelColor
    toolTip = String(localized: .bookmarkBadge)
    isHidden = true
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("BookmarkBadge is built in code") }

  var isBookmarked: Bool {
    get { !isHidden }
    set {
      isHidden = !newValue
      width.constant = newValue ? 12 : 0
    }
  }

  /// Puts the badge in an autolayout `cell` `inset` points before `end`, centered on the row, and keeps `content` short of it.
  func place(in cell: NSView, after content: NSView, before end: NSLayoutXAxisAnchor, inset: CGFloat = 0) {
    translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(self)
    NSLayoutConstraint.activate([
      width,
      trailingAnchor.constraint(equalTo: end, constant: -inset),
      centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      content.trailingAnchor.constraint(lessThanOrEqualTo: leadingAnchor, constant: -4)
    ])
  }
}
