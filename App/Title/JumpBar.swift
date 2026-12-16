import AppKit

/// The symbol for a conversation, in the jump bar and the conversations menu.
let conversationSymbol = "bubble.left.and.bubble.right"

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
    button.bezelStyle = .push
    button.controlSize = .small
    button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
    button.showsBorderOnlyWhileMouseInside = true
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
    row.detachesHiddenViews = false
    // As in Xcode, the chevron sits where the project's pop-up arrows show on hover, and gives way to them.
    // The gap after the chevron keeps the project's hover bezel clear of the conversation's icon.
    row.setCustomSpacing(-16, after: project)
    row.setCustomSpacing(4, after: chevron)
    project.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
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

  override func mouseEntered(with event: NSEvent) { chevron.isHidden = true }

  override func mouseExited(with event: NSEvent) { chevron.isHidden = false }

  @objc private func willPopUp(_ notification: Notification) {
    guard let segment = notification.object as? NSPopUpButton, let menu = segment.menu else { return }

    let (items, shown) = fill(segment)
    menu.items = items

    if let shown { segment.select(shown) }
  }

  func show(project name: String, icon: NSImage, session title: String) {
    let conversationIcon = NSImage(systemSymbolName: conversationSymbol, accessibilityDescription: nil)
    let shown: [(NSPopUpButton, String, NSImage?)] = [(project, name, icon), (session, title, conversationIcon)]

    for (segment, label, picture) in shown {
      let item = NSMenuItem(title: label, action: nil, keyEquivalent: "")
      // Trailing transparent space widens the gap between the icon and the title to Xcode's.
      item.image = picture.map { source in
        let image = NSImage(size: NSSize(width: 17.5, height: 14), flipped: false) { _ in
          source.draw(in: NSRect(x: 0, y: 0, width: 14, height: 14))
          return true
        }
        image.isTemplate = source.isTemplate
        return image
      }
      (segment.cell as? NSPopUpButtonCell)?.menuItem = item
    }
  }
}
