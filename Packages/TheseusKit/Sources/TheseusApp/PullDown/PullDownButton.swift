import AppKit

/// A button that acts on mouse-down, as a pop-up button opens, and stays lit while pressed. With an action, a `PullDownPopover` it
/// opens can take the press as a drag to a row, and keeps the button lit while it shows; the action goes up the responder chain.
/// With a menu, the button pulls the menu down itself, so a press can drag to an item and release to pick it, and a click outside
/// the menu, the button included, closes it.
class PullDownButton: NSButton {
  private var pullDown: NSMenu?
  /// Whether the popover this button opens is showing, which keeps the button lit.
  var showsPullDown = false { didSet { highlight(showsPullDown) } }

  init(action: Selector) {
    super.init(frame: .zero)
    title = ""
    self.action = action
  }

  init(menu: NSMenu) {
    pullDown = menu
    super.init(frame: .zero)
    title = ""
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PullDownButton is built in code") }

  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }

    highlight(true)

    guard let pullDown else {
      sendAction(action, to: target)
      return highlight(showsPullDown)
    }

    pullDown.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.maxY + 6 : -6), in: self)
    highlight(false)
  }
}
