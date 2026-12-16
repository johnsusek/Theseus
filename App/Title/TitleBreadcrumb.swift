import AppKit

/// The window's place, a toolbar item: the project's folder icon and name, a chevron, then the conversation on screen. Each
/// half pulls down its menu and stays lit while the menu is open. The optional Project and Session items are breadcrumbs that show one half.
final class TitleBreadcrumb: NSView {
  let project = BreadcrumbSegment(action: #selector(ProjectWindowController.switchProject(_:)))
  let session = BreadcrumbSegment(action: #selector(ProjectWindowController.switchSession(_:)))

  init(project showsProject: Bool = true, session showsSession: Bool = true) {
    super.init(frame: .zero)
    let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
    chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
    chevron.contentTintColor = .tertiaryLabelColor
    session.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
    session.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true

    let row = NSStackView(views: (showsProject ? [project] : []) + (showsProject && showsSession ? [chevron] : []) + (showsSession ? [session] : []))
    row.spacing = 0
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
      row.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])
    guard !showsSession else { return }

    // The Project item alone stretches to fill the toolbar space it sits in, such as a full-height sidebar's section.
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

/// One half of the breadcrumb: an optional icon and a name on a button whose bezel shows on hover, and stays while `isOpen`.
final class BreadcrumbSegment: NSButton {
  var isOpen = false {
    didSet { showsBorderOnlyWhileMouseInside = !isOpen }
  }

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

  /// Opens on mouse-down, as a pop-up button does, so the menu can take a drag that started here.
  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }

    sendAction(action, to: target)
  }

  func show(_ name: String, icon image: NSImage?) {
    if title != name { title = name }

    let icon = image?.copy() as? NSImage
    icon?.size = NSSize(width: 16, height: 16)
    self.image = icon
  }
}
