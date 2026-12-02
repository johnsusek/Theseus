import AppKit

/// The model, effort and permission mode menus in a row: large above a blank conversation's prompt, small inside the prompt once it has started.
final class PickMenus: NSStackView {
  let model = NSPopUpButton(frame: .zero, pullsDown: true)
  let effort = NSPopUpButton(frame: .zero, pullsDown: true)
  let mode = NSPopUpButton(frame: .zero, pullsDown: true)
  /// The items of a menu, asked for when it is about to open.
  var menuItems: (SessionMenu) -> [NSMenuItem] = { _ in [] }

  init(isSmall: Bool) {
    super.init(frame: .zero)
    spacing = isSmall ? 10 : 12

    for (menu, kind, label) in [(model, SessionMenu.model, String(localized: .menuSessionModel)), (effort, .effort, String(localized: .menuSessionEffort)), (mode, .mode, String(localized: .menuSessionPermissionMode))] {
      menu.tag = kind.rawValue
      menu.isBordered = false
      menu.font = .systemFont(ofSize: isSmall ? NSFont.smallSystemFontSize : NSFont.systemFontSize)
      menu.toolTip = label
      menu.setAccessibilityLabel(label)
      menu.addItem(withTitle: "")
      (menu.cell as? NSPopUpButtonCell)?.arrowPosition = isSmall ? .arrowAtBottom : .noArrow

      if isSmall {
        menu.contentTintColor = .secondaryLabelColor
        menu.setContentCompressionResistancePriority(.required, for: .horizontal)
      }

      NotificationCenter.default.addObserver(self, selector: #selector(fillMenu(_:)), name: NSPopUpButton.willPopUpNotification, object: menu)
      addArrangedSubview(menu)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PickMenus is built in code") }

  /// The titles of the current picks, where an empty title hides its menu. Fast mode puts a bolt on the model.
  func show(model modelTitle: String, effort effortTitle: String, mode modeTitle: String, isFast: Bool) {
    model.isHidden = modelTitle.isEmpty
    effort.isHidden = effortTitle.isEmpty
    mode.isHidden = modeTitle.isEmpty
    model.menu?.items.first?.title = modelTitle
    model.menu?.items.first?.image = isFast ? fastModeImage : nil
    effort.menu?.items.first?.title = effortTitle
    mode.menu?.items.first?.title = modeTitle
  }

  /// A pull-down's first item is its title. The rest are built when the menu opens, so they are current.
  @objc private func fillMenu(_ note: Notification) {
    guard let button = note.object as? NSPopUpButton, let menu = button.menu, let kind = SessionMenu(rawValue: button.tag) else { return }

    while menu.numberOfItems > 1 { menu.removeItem(at: 1) }

    for item in menuItems(kind) { menu.addItem(item) }
  }
}
