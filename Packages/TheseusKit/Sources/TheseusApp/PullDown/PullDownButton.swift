import AppKit

/// A button that sends its action on mouse-down, as a pop-up button opens, so a `PullDownPopover` it opens can take the press as a
/// drag to a row. The action goes up the responder chain.
class PullDownButton: NSButton {
  init(action: Selector) {
    super.init(frame: .zero)
    title = ""
    self.action = action
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PullDownButton is built in code") }

  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }

    sendAction(action, to: target)
  }
}
