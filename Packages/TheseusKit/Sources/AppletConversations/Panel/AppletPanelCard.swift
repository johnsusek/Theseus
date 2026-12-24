import AppKit

/// A card under a panel's title bar for something that waits on the person's click: capabilities the applet's manifest added, which the
/// applet runs without until then, or a trigger Claude wrote or changed, which never runs until it is approved. Each kind has one card.
@MainActor
enum AppletPanelCard {
  enum Kind: String {
    case grant = "applet-grant-card"
    case trigger = "applet-trigger-card"

    var symbol: String {
      switch self {
      case .grant: "lock.open"
      case .trigger: "bolt"
      }
    }
  }

  /// Shows `lines` and a button titled `button` in `window`, or takes the card of that kind away when there are no lines.
  static func show(_ kind: Kind, _ lines: [String], button: String, in window: NSWindow, action: @escaping () -> Void) {
    let identifier = NSUserInterfaceItemIdentifier(kind.rawValue)

    if let index = window.titlebarAccessoryViewControllers.firstIndex(where: { $0.view.identifier == identifier }) { window.removeTitlebarAccessoryViewController(at: index) }

    guard !lines.isEmpty else { return }

    let text = NSTextField(wrappingLabelWithString: lines.joined(separator: "\n"))
    let control = NSButton(title: button, target: nil, action: nil)
    let icon = NSImageView(image: NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil) ?? NSImage())
    let row = NSStackView(views: [icon, text, control])
    let controller = Card()

    controller.action = action
    text.isSelectable = true
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    control.target = controller
    control.action = #selector(Card.pressed(_:))
    row.identifier = identifier
    row.alignment = .centerY
    row.spacing = 8
    row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
    controller.view = row
    controller.layoutAttribute = .bottom
    window.addTitlebarAccessoryViewController(controller)
  }

  /// The window keeps its accessories, so the card's controller holds the button's action.
  private final class Card: NSTitlebarAccessoryViewController {
    var action: () -> Void = {}

    @objc func pressed(_ sender: Any?) { action() }
  }
}
