import AppKit

/// The window's place, a toolbar item: the project's folder icon and name, a chevron, then the conversation on screen. Each
/// half pulls down its menu and stays lit while the menu is open. The optional Project and Session items are breadcrumbs that show one half.
final class TitleBreadcrumb: NSView {
  let project = BreadcrumbSegment()
  let session = BreadcrumbSegment()

  init(project showsProject: Bool = true, session showsSession: Bool = true) {
    super.init(frame: .zero)
    let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.compact.right", accessibilityDescription: nil) ?? NSImage())
    chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    chevron.contentTintColor = .secondaryLabelColor
    session.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
    session.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true

    let row = NSStackView(views: (showsProject ? [project] : []) + (showsProject && showsSession ? [chevron] : []) + (showsSession ? [session] : []))
    row.spacing = 0
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
    ])
    guard !showsSession else { return }

    // The Project item alone stretches to fill the toolbar space it sits in.
    project.alignment = .left
    project.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TitleBreadcrumb is built in code") }

  func show(project name: String, icon: NSImage, session title: String) {
    project.show(name, icon: icon)
    project.toolTip = withShortcut(String(localized: .toolbarSwitchProject), #selector(ProjectWindowController.switchProject(_:)))
    session.show(title, icon: nil)
    session.toolTip = withShortcut(String(localized: .toolbarSwitchSession), #selector(ProjectWindowController.switchSession(_:)))
  }
}

/// One half of the breadcrumb: an optional icon and a name on a button whose bezel shows on hover, and stays while its menu is open.
/// A click opens a menu of the items `fill` gives, with the shown one over the icon.
final class BreadcrumbSegment: NSButton {
  var fill: () -> (items: [NSMenuItem], shown: NSMenuItem?) = { ([], nil) }
  private let choices = NSMenu()

  init() {
    super.init(frame: .zero)
    title = ""
    bezelStyle = .accessoryBarAction
    showsBorderOnlyWhileMouseInside = true
    imagePosition = .imageLeading
    imageHugsTitle = true
    font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    lineBreakMode = .byTruncatingTail
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("BreadcrumbSegment is built in code") }

  /// Opens on mouse-down, as a pop-up button does, so the menu can take a drag that started here.
  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }

    open()
  }

  override func performClick(_ sender: Any?) { open() }

  private func open() {
    let (items, shown) = fill()
    choices.items = items
    // The menu's item starts about 11 points left of its icon and is about 22 points tall.
    let top = isFlipped ? bounds.midY - 11 : bounds.midY + 11
    showsBorderOnlyWhileMouseInside = false
    choices.popUp(positioning: shown, at: NSPoint(x: -11, y: top), in: self)
    showsBorderOnlyWhileMouseInside = true
  }

  func show(_ name: String, icon image: NSImage?) {
    if title != name { title = name }

    self.image = image.map { titledIcon($0, side: 16) }
  }
}

/// `source` drawn `side` points square with transparent space after it, so the gap to a button's title matches a menu item's.
func titledIcon(_ source: NSImage, side: CGFloat) -> NSImage {
  let icon = NSImage(size: NSSize(width: side + 3, height: side), flipped: false) { _ in
    source.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    return true
  }
  icon.isTemplate = source.isTemplate
  return icon
}
