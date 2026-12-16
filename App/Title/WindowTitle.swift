import AppKit

/// The window's title over its subtitle, a toolbar item set in the fonts AppKit uses for a visible title, for the conversation on screen and its project.
final class WindowTitle: NSView {
  private let title = NSTextField(labelWithString: "")
  private let subtitle = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)
    title.font = .preferredFont(forTextStyle: .headline)
    subtitle.font = .preferredFont(forTextStyle: .subheadline)
    subtitle.textColor = .secondaryLabelColor

    for label in [title, subtitle] {
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
      label.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
    }

    let column = NSStackView(views: [title, subtitle])
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 0
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: topAnchor),
      column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
      column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      column.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("WindowTitle is built in code") }

  func show(title text: String, subtitle detail: String) {
    if title.stringValue != text { title.stringValue = text }

    if subtitle.stringValue != detail { subtitle.stringValue = detail }
  }
}
