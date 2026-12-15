import AppKit

/// What the Viewer's content shows in place of a page or a file: a symbol, a line, and a detail such as the path that is missing.
package final class ViewerPlaceholder: NSView {
  private let symbol = NSImageView()
  private let title = NSTextField(labelWithString: "")
  private let detail = NSTextField(wrappingLabelWithString: "")

  package init() {
    super.init(frame: .zero)

    let column = NSStackView(views: [symbol, title, detail])

    symbol.symbolConfiguration = .init(pointSize: 34, weight: .regular)
    symbol.contentTintColor = .tertiaryLabelColor
    title.font = .systemFont(ofSize: 15, weight: .semibold)
    title.textColor = .secondaryLabelColor
    detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    detail.textColor = .tertiaryLabelColor
    detail.alignment = .center
    detail.isSelectable = true
    detail.maximumNumberOfLines = 3
    detail.lineBreakMode = .byTruncatingMiddle
    column.orientation = .vertical
    column.spacing = 8
    column.translatesAutoresizingMaskIntoConstraints = false
    addSubview(column)

    // The margin gives way while the view is still zero-wide, before its first layout.
    let margin = column.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48)
    margin.priority = .defaultHigh
    NSLayoutConstraint.activate([
      column.centerXAnchor.constraint(equalTo: centerXAnchor),
      column.centerYAnchor.constraint(equalTo: centerYAnchor),
      margin
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerPlaceholder is built in code") }

  /// With no symbol only the line and the detail show.
  package func show(symbol name: String?, title text: String, detail more: String = "") {
    symbol.image = name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    symbol.isHidden = name == nil
    title.stringValue = text
    detail.stringValue = more
    detail.isHidden = more.isEmpty
  }
}
