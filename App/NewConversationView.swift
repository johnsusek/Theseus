import AppKit

/// A blank conversation's picks, in one row above the prompt: the favorites and an Other menu once there is a favorite,
/// else the model and effort menus, then the permission mode menu.
final class NewConversationView: NSView {
  let favorites = NSSegmentedControl()
  let other = NSPopUpButton(frame: .zero, pullsDown: true)
  let model = NSPopUpButton(frame: .zero, pullsDown: true)
  let effort = NSPopUpButton(frame: .zero, pullsDown: true)
  let mode = NSPopUpButton(frame: .zero, pullsDown: true)
  /// The items of a menu, asked for when it is about to open.
  var menuItems: (NSPopUpButton) -> [NSMenuItem] = { _ in [] }

  /// A favorite's segment: its title, and why it cannot be picked, if it cannot.
  struct Segment: Equatable {
    var title: String
    var tooltip: String
    var problem: String?
  }

  init() {
    super.init(frame: .zero)

    for (menu, label) in [(other, String(localized: .favoritesOther)), (model, String(localized: .menuSessionModel)), (effort, String(localized: .menuSessionEffort)), (mode, String(localized: .menuSessionPermissionMode))] {
      menu.isBordered = false
      menu.font = .systemFont(ofSize: NSFont.systemFontSize)
      menu.toolTip = label
      menu.setAccessibilityLabel(label)
      menu.addItem(withTitle: "")
      (menu.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      NotificationCenter.default.addObserver(self, selector: #selector(fillMenu(_:)), name: NSPopUpButton.willPopUpNotification, object: menu)
    }

    favorites.trackingMode = .selectOne
    favorites.setAccessibilityLabel(String(localized: .favoritesMenu))

    let row = NSStackView(views: [favorites, other, model, effort, mode])
    row.spacing = 12
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)

    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor)
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("NewConversationView is built in code") }

  /// The titles of the current picks. A model without effort levels hides the effort menu.
  /// With favorites, `selected` is the one the session runs with; with none selected the Other menu names the model and effort instead.
  func show(model modelTitle: String, effort effortTitle: String, mode modeTitle: String, segments: [Segment], selected: Int?) {
    let hasFavorites = !segments.isEmpty
    favorites.isHidden = !hasFavorites
    other.isHidden = !hasFavorites
    model.isHidden = hasFavorites
    effort.isHidden = hasFavorites || effortTitle.isEmpty
    model.menu?.items.first?.title = modelTitle
    effort.menu?.items.first?.title = effortTitle
    mode.menu?.items.first?.title = modeTitle
    other.menu?.items.first?.title = selected == nil ? [modelTitle, effortTitle].filter { !$0.isEmpty }.joined(separator: " ") : String(localized: .favoritesOther)

    if favorites.segmentCount != segments.count { favorites.segmentCount = segments.count }

    for (index, segment) in segments.enumerated() {
      favorites.setLabel(segment.title, forSegment: index)
      favorites.setToolTip(segment.problem ?? segment.tooltip, forSegment: index)
      favorites.setEnabled(segment.problem == nil, forSegment: index)
    }

    favorites.selectedSegment = selected ?? -1
  }

  /// A pull-down's first item is its title. The rest are built when the menu opens, so they are current.
  @objc private func fillMenu(_ note: Notification) {
    guard let button = note.object as? NSPopUpButton, let menu = button.menu else { return }

    while menu.numberOfItems > 1 { menu.removeItem(at: 1) }

    for item in menuItems(button) { menu.addItem(item) }
  }
}
