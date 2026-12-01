import AppKit

/// A blank conversation's picks, in one row centered above the prompt: the model, effort and permission mode menus.
final class NewConversationView: NSView {
  let model = NSPopUpButton(frame: .zero, pullsDown: true)
  let effort = NSPopUpButton(frame: .zero, pullsDown: true)
  let mode = NSPopUpButton(frame: .zero, pullsDown: true)
  /// The items of a menu, asked for when it is about to open.
  var menuItems: (NSPopUpButton) -> [NSMenuItem] = { _ in [] }

  init() {
    let menus = NSStackView(views: [model, effort, mode])
    super.init(frame: .zero)

    for (menu, label) in [(model, String(localized: .menuSessionModel)), (effort, String(localized: .menuSessionEffort)), (mode, String(localized: .menuSessionPermissionMode))] {
      menu.isBordered = false
      menu.font = .systemFont(ofSize: NSFont.systemFontSize)
      menu.toolTip = label
      menu.setAccessibilityLabel(label)
      menu.addItem(withTitle: "")
      (menu.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      NotificationCenter.default.addObserver(self, selector: #selector(fillMenu(_:)), name: NSPopUpButton.willPopUpNotification, object: menu)
    }

    menus.spacing = 12
    menus.translatesAutoresizingMaskIntoConstraints = false
    addSubview(menus)

    // Centering gives way before the row leaves the prompt's width.
    let centered = menus.centerXAnchor.constraint(equalTo: centerXAnchor)
    let hugs = heightAnchor.constraint(equalToConstant: 0)
    centered.priority = .defaultHigh
    hugs.priority = .defaultLow

    NSLayoutConstraint.activate([
      centered,
      hugs,
      menus.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
      menus.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
      menus.centerYAnchor.constraint(equalTo: centerYAnchor),
      menus.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
      menus.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("NewConversationView is built in code") }

  /// Clicks between the menus reach the transcript under the row.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  /// The titles of the current picks. A model without effort levels hides the effort menu.
  func show(model modelTitle: String, effort effortTitle: String, mode modeTitle: String) {
    effort.isHidden = effortTitle.isEmpty
    model.menu?.items.first?.title = modelTitle
    effort.menu?.items.first?.title = effortTitle
    mode.menu?.items.first?.title = modeTitle
  }

  /// A pull-down's first item is its title. The rest are built when the menu opens, so they are current.
  @objc private func fillMenu(_ note: Notification) {
    guard let button = note.object as? NSPopUpButton, let menu = button.menu else { return }

    while menu.numberOfItems > 1 { menu.removeItem(at: 1) }

    for item in menuItems(button) { menu.addItem(item) }
  }
}
