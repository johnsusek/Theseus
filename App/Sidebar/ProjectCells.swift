import AppKit
import TheseusCore

/// A project's row in the projects popover and the projects column: the folder icon, the name, and the project's status strip at the
/// trailing edge. The popover adds a check on the window's own project; a second line under the name says what the project's most
/// urgent session is doing, or how long ago the project was last active.
final class ProjectCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("ProjectCell")
  /// The second line's height, which a two-line row adds to the table's row height.
  static let detailHeight = ceil(NSFont.systemFont(ofSize: NSFont.smallSystemFontSize).boundingRectForFont.height)
  private let check = NSImageView()
  private let icon = NSImageView()
  private let name = cellLabel()
  private let detail = cellLabel(.secondaryLabelColor)
  private let strip = NSImageView()

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    textField = name
    imageView = icon
    check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
    check.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    strip.setContentHuggingPriority(.required, for: .horizontal)
    strip.setContentCompressionResistancePriority(.required, for: .horizontal)

    let lines = NSStackView(views: [name, detail])
    lines.orientation = .vertical
    lines.alignment = .leading
    lines.spacing = 0
    lines.setHuggingPriority(.defaultLow, for: .horizontal)

    let row = NSStackView(views: [check, icon, lines, strip])
    row.spacing = 6
    row.setHuggingPriority(.defaultLow, for: .horizontal)
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      check.widthAnchor.constraint(equalToConstant: 12),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectCell is built in code") }

  override var backgroundStyle: NSView.BackgroundStyle {
    didSet { detail.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor }
  }

  /// `isCurrent` nil leaves out the check's column; a nil `detail` leaves out the second line.
  func show(_ entry: ProjectEntry, isCurrent: Bool?, detail text: String? = nil) {
    check.isHidden = isCurrent == nil
    check.alphaValue = isCurrent == true ? 1 : 0
    icon.image = folderIcon(entry.path)
    name.stringValue = entry.name
    detail.isHidden = text == nil
    detail.stringValue = text ?? ""
    strip.image = statusStrip(entry.marks, slots: entry.marks.count)
    strip.isHidden = entry.marks.isEmpty
    toolTip = entry.path.path
    setAccessibilityLabel(([entry.name] + entry.marks.map(\.title) + [text ?? ""]).filter { !$0.isEmpty }.joined(separator: ", "))
  }
}
