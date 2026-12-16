import AppKit

/// The bar across the top of the conversation, as in Xcode: a pop-up button for the project and one for the conversation on screen.
/// Each menu fills as it opens and opens with the one on screen over its button.
final class JumpBar: NSSplitViewItemAccessoryViewController {
  let project = JumpBar.segment()
  let session = JumpBar.segment()
  private let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.compact.right", accessibilityDescription: nil) ?? NSImage())
  private let row = NSStackView()
  /// The items of `segment`'s menu, and the one to open over the button.
  var fill: (_ segment: NSPopUpButton) -> (items: [NSMenuItem], shown: NSMenuItem?) = { _ in ([], nil) }

  override init(nibName: NSNib.Name?, bundle: Bundle?) {
    super.init(nibName: nibName, bundle: bundle)
    // The standard insets add a gap above the bar, so its label sits low.
    automaticallyAppliesContentInsets = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("JumpBar is built in code") }

  private static func segment() -> NSPopUpButton {
    let button = TightPopUpButton(frame: .zero, pullsDown: false)
    button.bezelStyle = .automatic
    button.controlSize = .small
    button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
    button.showsBorderOnlyWhileMouseInside = true
    button.borderShape = .roundedRectangle
    button.prefersCompactControlSizeMetrics = true
    button.usesItemFromMenu = false
    button.altersStateOfSelectedItem = false
    return button
  }

  override func loadView() {
    chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: NSFont.systemFontSize(for: .small), weight: .regular)
    chevron.contentTintColor = .secondaryLabelColor
    session.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
    session.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
    project.toolTip = withShortcut(String(localized: .toolbarSwitchProject), #selector(ProjectWindowController.switchProject(_:)))
    session.toolTip = withShortcut(String(localized: .toolbarSwitchSession), #selector(ProjectWindowController.switchSession(_:)))

    for segment in [project, session] {
      NotificationCenter.default.addObserver(self, selector: #selector(willPopUp(_:)), name: NSPopUpButton.willPopUpNotification, object: segment)
    }

    row.setViews([project, chevron, session], in: .leading)
    row.spacing = 0
    // The chevron tucks under the project button's pop-up arrows, so the hover bezel covers it.
    row.addSubview(chevron, positioned: .below, relativeTo: project)
    project.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    NotificationCenter.default.addObserver(self, selector: #selector(projectMenuClosed), name: NSMenu.didEndTrackingNotification, object: project.menu)
    let separator = NSBox()
    separator.boxType = .separator
    let bar = NSView()

    for view in [row, separator] {
      view.translatesAutoresizingMaskIntoConstraints = false
      bar.addSubview(view)
    }

    NSLayoutConstraint.activate([
      bar.heightAnchor.constraint(equalToConstant: 28),
      row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 4),
      row.trailingAnchor.constraint(lessThanOrEqualTo: bar.trailingAnchor, constant: -8),
      row.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
      separator.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
      separator.bottomAnchor.constraint(equalTo: bar.bottomAnchor)
    ])
    view = bar
  }

  /// Pulls the chevron left into the project button's arrow space, so the gap from the project name to the chevron
  /// matches the gap from the chevron to the conversation name.
  override func viewDidLayout() {
    super.viewDidLayout()
    guard let projectCell = project.cell as? NSPopUpButtonCell, let sessionCell = session.cell as? NSPopUpButtonCell, let font = project.font else { return }

    // Glyph ink, not advance widths, so the side bearings of the last and first letters don't skew the gaps.
    let ink = { (title: String?) in (title ?? "").boundingRect(with: .zero, options: [.usesLineFragmentOrigin, .usesDeviceMetrics], attributes: [.font: font]) }
    let textEnd = projectCell.titleRect(forBounds: project.bounds).minX + ink(projectCell.menuItem?.title).maxX
    let textStart = sessionCell.titleRect(forBounds: session.bounds).minX + ink(sessionCell.menuItem?.title).minX
    // The stack spaces alignment rects, and the hover bezel fills the project's alignment rect. From the project name to
    // its bezel edge, and from the conversation's alignment edge to its name:
    let arrows = project.bounds.width - project.alignmentRectInsets.right - textEnd
    let lead = textStart - session.alignmentRectInsets.left
    // Both gaps around the chevron stay equal and wide enough that the bezel ends 3 points before the conversation name.
    let scale = view.window?.backingScaleFactor ?? 2
    let gap = (max(lead, (3 + arrows - chevron.bounds.width) / 2) * scale).rounded(.up) / scale

    if row.customSpacing(after: project) != gap - arrows { row.setCustomSpacing(gap - arrows, after: project) }

    if row.customSpacing(after: chevron) != gap - lead { row.setCustomSpacing(gap - lead, after: chevron) }
  }

  /// The hover bezel is translucent, so the chevron under it hides while the pointer is over the project or its menu is open.
  override func mouseEntered(with event: NSEvent) { chevron.alphaValue = 0 }

  override func mouseExited(with event: NSEvent) {
    guard !projectMenuOpen else { return }

    chevron.alphaValue = 1
  }

  private var projectMenuOpen = false

  @objc private func projectMenuClosed() {
    projectMenuOpen = false
    let pointer = project.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
    chevron.alphaValue = project.bounds.contains(pointer) ? 0 : 1
  }

  @objc private func willPopUp(_ notification: Notification) {
    guard let segment = notification.object as? NSPopUpButton, let menu = segment.menu else { return }

    if segment == project {
      projectMenuOpen = true
      chevron.alphaValue = 0
    }

    let (items, shown) = fill(segment)
    menu.items = items

    if let shown { segment.select(shown) }
  }

  func show(project name: String, icon: NSImage, session title: String) {
    let shown: [(NSPopUpButton, String, NSImage?)] = [(project, name, icon), (session, title, nil)]

    for (segment, label, picture) in shown {
      let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
      item.image = picture.map { titledIcon($0, side: 14) }
      (segment.cell as? NSPopUpButtonCell)?.menuItem = item
    }
  }
}

/// A pop-up button 4 points narrower than its natural size, which pulls its arrows closer to the label; any more truncates the label.
final class TightPopUpButton: NSPopUpButton {
  override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width - 4, height: super.intrinsicContentSize.height) }
}
