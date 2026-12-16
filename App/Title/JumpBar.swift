import AppKit

/// The bar across the top of the conversation, as in Xcode: a pop-up button for the project and one for the conversation on screen.
/// Each menu fills as it opens and opens with the one on screen over its button.
final class JumpBar: NSSplitViewItemAccessoryViewController {
  let project = JumpBar.segment()
  let session = JumpBar.segment()
  private let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.compact.right", accessibilityDescription: nil) ?? NSImage())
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
    let button = NSPopUpButton(frame: .zero, pullsDown: false)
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
    chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
    chevron.contentTintColor = .secondaryLabelColor
    session.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
    session.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
    project.toolTip = withShortcut(String(localized: .toolbarSwitchProject), #selector(ProjectWindowController.switchProject(_:)))
    session.toolTip = withShortcut(String(localized: .toolbarSwitchSession), #selector(ProjectWindowController.switchSession(_:)))

    for segment in [project, session] {
      NotificationCenter.default.addObserver(self, selector: #selector(willPopUp(_:)), name: NSPopUpButton.willPopUpNotification, object: segment)
    }

    let row = NSStackView(views: [project, chevron, session])
    row.spacing = 0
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

  @objc private func willPopUp(_ notification: Notification) {
    guard let segment = notification.object as? NSPopUpButton, let menu = segment.menu else { return }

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
