import AppKit
import TheseusCore

/// A project's row in the projects popover and the sidebar's projects panel: a check on the window's own project in the popover, the
/// folder icon, the name, and the project's status strip at the trailing edge.
final class ProjectCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("ProjectCell")
  private let check = NSImageView()
  private let icon = NSImageView()
  private let name = cellLabel()
  private let strip = NSImageView()

  init(checks: Bool = true) {
    super.init(frame: .zero)
    identifier = Self.identifier
    textField = name
    imageView = icon
    check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
    check.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    check.isHidden = !checks
    name.setContentHuggingPriority(.defaultLow, for: .horizontal)
    strip.setContentHuggingPriority(.required, for: .horizontal)
    strip.setContentCompressionResistancePriority(.required, for: .horizontal)

    let row = NSStackView(views: [check, icon, name, strip])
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

  func show(_ entry: ProjectEntry, isCurrent: Bool) {
    check.alphaValue = isCurrent ? 1 : 0
    icon.image = folderIcon(entry.path)
    name.stringValue = entry.name
    strip.image = statusStrip(entry.marks, slots: entry.marks.count)
    strip.isHidden = entry.marks.isEmpty
    toolTip = entry.path.path
    setAccessibilityLabel(([entry.name] + entry.marks.map(\.title)).joined(separator: ", "))
  }
}
