import AppKit

/// One line: a kind icon, the title, and dimmed text at the right edge. A selected row's text reads in the selection's own colors.
final class SearchResultCell: NSTableCellView {
  private let icon = NSImageView()
  private let title = NSTextField(labelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private var titleText = NSAttributedString()
  private var leading: NSLayoutConstraint?

  init(_ identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
    icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
    icon.contentTintColor = .secondaryLabelColor
    detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    detail.textColor = .tertiaryLabelColor

    for label in [title, detail] {
      label.maximumNumberOfLines = 1
      label.cell?.usesSingleLineMode = true
    }

    title.lineBreakMode = .byTruncatingTail
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    detail.lineBreakMode = .byTruncatingHead
    detail.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    detail.setContentHuggingPriority(.required, for: .horizontal)

    for view in [icon, title, detail] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }

    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      icon.centerYAnchor.constraint(equalTo: centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),
      title.centerYAnchor.constraint(equalTo: centerYAnchor),
      detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
      detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
      detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.5)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("SearchResultCell is built in code") }

  /// A row with no icon starts its title at the icon's place.
  func show(icon image: NSImage?, title text: NSAttributedString, detail: String) {
    icon.image = image
    icon.isHidden = image == nil
    leading?.isActive = false
    leading = image == nil ? title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4) : title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)
    leading?.isActive = true
    // A paragraph style in the attributed title replaces the label's own line break mode, so the ellipsis goes in the text.
    let truncating = NSMutableParagraphStyle()
    truncating.lineBreakMode = .byTruncatingTail
    let shown = NSMutableAttributedString(attributedString: text)
    shown.addAttribute(.paragraphStyle, value: truncating, range: NSRange(location: 0, length: shown.length))
    titleText = shown
    self.detail.stringValue = detail
    showColors()
  }

  override var backgroundStyle: NSView.BackgroundStyle {
    didSet { showColors() }
  }

  private func showColors() {
    let selected = backgroundStyle == .emphasized
    icon.contentTintColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
    detail.textColor = selected ? .alternateSelectedControlTextColor : .tertiaryLabelColor

    guard selected else { return title.attributedStringValue = titleText }

    let shown = NSMutableAttributedString(attributedString: titleText)
    shown.addAttribute(.foregroundColor, value: NSColor.alternateSelectedControlTextColor, range: NSRange(location: 0, length: shown.length))
    title.attributedStringValue = shown
  }
}
