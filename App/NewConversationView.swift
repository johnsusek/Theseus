import AppKit

/// A blank conversation's picks, in one row centered above the prompt.
final class NewConversationView: NSView {
  let menus = PickMenus(isSmall: false)

  init() {
    super.init(frame: .zero)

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
}
