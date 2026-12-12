import AppKit
import TheseusCore

/// A project's row in the projects popover and a window's sidebar: the folder icon, the name, and the project's status strip at the
/// trailing edge. The popover adds a check on the window's own project. A sidebar row with `onNew` set shows a + button in place of
/// the strip while the pointer is over it.
final class ProjectCell: NSTableCellView {
  static let identifier = NSUserInterfaceItemIdentifier("ProjectCell")
  private let check = NSImageView()
  private let icon = NSImageView()
  private let name = cellLabel()
  private let strip = NSImageView()
  private let add = NSButton()
  private var hasMarks = false
  private var isHovered = false
  var onNew: (() -> Void)? {
    didSet { showHover() }
  }

  init() {
    super.init(frame: .zero)
    identifier = Self.identifier
    textField = name
    imageView = icon
    check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
    check.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    // The name takes the row's spare width, so the strip and the + sit at the trailing edge.
    name.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
    strip.setContentHuggingPriority(.required, for: .horizontal)
    strip.setContentCompressionResistancePriority(.required, for: .horizontal)
    let title = String(localized: .conversationNew)
    add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: title)
    add.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
    add.isBordered = false
    add.toolTip = title
    add.target = self
    add.action = #selector(newConversation(_:))
    add.isHidden = true
    add.setContentHuggingPriority(.required, for: .horizontal)

    let row = NSStackView(views: [check, icon, name, strip, add])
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

  override func prepareForReuse() {
    super.prepareForReuse()
    isHovered = false
    showHover()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()

    for area in trackingAreas { removeTrackingArea(area) }

    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    showHover()
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    showHover()
  }

  private func showHover() {
    let offersNew = isHovered && onNew != nil
    add.isHidden = !offersNew
    strip.isHidden = offersNew || !hasMarks
  }

  @objc private func newConversation(_ sender: Any?) { onNew?() }

  /// `isCurrent` nil leaves out the check's column; `showsMarks` false leaves out the strip.
  func show(_ entry: ProjectEntry, isCurrent: Bool?, showsMarks: Bool = true) {
    let marks = showsMarks ? entry.marks : []
    check.isHidden = isCurrent == nil
    check.alphaValue = isCurrent == true ? 1 : 0
    icon.image = folderIcon(entry.path)
    name.stringValue = entry.name
    strip.image = statusStrip(marks, slots: marks.count)
    hasMarks = !marks.isEmpty
    toolTip = entry.path.path
    setAccessibilityLabel(([entry.name] + marks.map(\.title)).joined(separator: ", "))
    showHover()
  }
}
