import AppKit
import ConversationKit

/// The window's place, a toolbar item: the project's folder icon and name, a chevron, then the conversation on screen. Each
/// half opens its pull-down and stays lit while the pull-down is open. The optional Project and Session items are breadcrumbs that show one half.
final class TitleBreadcrumb: NSView {
  let project = BreadcrumbSegment(action: #selector(ProjectWindowController.switchProject(_:)))
  let session = BreadcrumbSegment(action: #selector(ProjectWindowController.switchSession(_:)))

  init(project showsProject: Bool = true, session showsSession: Bool = true) {
    super.init(frame: .zero)
    let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.compact.right", accessibilityDescription: nil) ?? NSImage())
    chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    chevron.contentTintColor = .secondaryLabelColor
    // Both halves truncate down to these minimums, the session first, before the toolbar moves other items to its overflow menu.
    project.setContentCompressionResistancePriority(.fittingSizeCompression + 2, for: .horizontal)
    session.setContentCompressionResistancePriority(.fittingSizeCompression + 1, for: .horizontal)
    project.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
    session.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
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

/// One half of the breadcrumb: an optional icon and a name on a button whose bezel shows on hover, and stays while its pull-down is
/// open. Its action goes up the responder chain to the window's controller.
final class BreadcrumbSegment: NSButton {
  init(action: Selector) {
    super.init(frame: .zero)
    title = ""
    bezelStyle = .accessoryBarAction
    showsBorderOnlyWhileMouseInside = true
    imagePosition = .imageLeading
    imageHugsTitle = true
    font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    lineBreakMode = .byTruncatingTail
    self.action = action
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("BreadcrumbSegment is built in code") }

  /// Opens on mouse-down, as a pop-up button does, so the pull-down's rows can take a drag that started here.
  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }

    sendAction(action, to: target)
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
