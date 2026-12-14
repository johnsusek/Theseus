import AppKit

/// A row of the Info list: a section header, a fact under its caption, or a named item with a count or status at its trailing edge.
final class InfoRow {
  let title: String
  let caption: String?
  let trailing: String?
  let symbol: String?
  let tint: NSColor
  let toolTip: String?
  /// Shown in the Viewer on a click.
  let file: URL?
  let isDimmed: Bool
  /// A path or address, which keeps its end when the row is too narrow.
  let isPath: Bool
  let children: [InfoRow]
  var isHeader = false
  /// The titles from its section down, so a rebuilt list finds the row again.
  var key = ""

  init(_ title: String, caption: String? = nil, trailing: String? = nil, symbol: String? = nil, tint: NSColor = .secondaryLabelColor, toolTip: String? = nil, file: URL? = nil, isDimmed: Bool = false, isPath: Bool = false, children: [InfoRow] = []) {
    self.title = title
    self.caption = caption
    self.trailing = trailing
    self.symbol = symbol
    self.tint = tint
    self.toolTip = toolTip
    self.file = file
    self.isDimmed = isDimmed
    self.isPath = isPath
    self.children = children
  }
}

/// An Info row's cell: a symbol, the title under an optional caption, and a count or status at the trailing edge.
final class InfoCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("InfoCell")
  private let symbol = NSImageView()
  private let caption = cellLabel(.secondaryLabelColor)
  private let title = cellLabel()
  private let trailing = cellLabel(.secondaryLabelColor)

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
    symbol.setContentHuggingPriority(.required, for: .horizontal)
    trailing.setContentHuggingPriority(.required, for: .horizontal)
    trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
    let text = NSStackView(views: [caption, title])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 1
    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    let row = NSStackView(views: [symbol, text, spacer, trailing])
    row.alignment = .centerY
    row.spacing = 6
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      row.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("InfoCell is built in code") }

  func show(_ row: InfoRow) {
    symbol.image = row.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    symbol.contentTintColor = row.tint
    symbol.isHidden = row.symbol == nil
    caption.stringValue = row.caption ?? ""
    caption.isHidden = row.caption == nil
    title.stringValue = row.title
    title.textColor = row.isDimmed ? .secondaryLabelColor : .labelColor
    title.lineBreakMode = row.isPath ? .byTruncatingMiddle : .byTruncatingTail
    trailing.stringValue = row.trailing ?? ""
    trailing.isHidden = row.trailing == nil
    toolTip = row.toolTip ?? row.title
  }
}
