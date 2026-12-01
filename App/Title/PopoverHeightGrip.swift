import AppKit

/// A strip along a list popover's bottom edge. Dragging it sets how tall the popover may grow, saved under `key`; the popover
/// still shrinks to fit fewer rows.
final class PopoverHeightGrip: NSView {
  let key: String
  /// Runs as the limit changes, so the popover can fit itself again.
  var onChange: () -> Void = {}
  private var start: (mouse: CGFloat, height: CGFloat)?

  /// The tallest the popover grows.
  var limit: CGFloat {
    let saved = UserDefaults.standard.double(forKey: key)
    return saved > 0 ? saved : 560
  }

  init(key: String) {
    self.key = key
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PopoverHeightGrip is built in code") }

  /// The popover height that shows `rows` points of `scroll`'s rows without scrolling, up to the limit. Once laid out it measures
  /// everything around the rows, the scroll view's insets included; before that it counts the views' fitting height.
  func height(rows: CGFloat, in scroll: NSScrollView) -> CGFloat {
    guard let view = scroll.superview else { return limit }

    let insets = scroll.contentInsets
    let chrome = scroll.frame.height > 0 ? view.frame.height - scroll.contentView.bounds.height + insets.top + insets.bottom : view.fittingSize.height
    return min(chrome + max(rows + 10, 100), limit)
  }

  /// Pins the grip to the bottom edge of `view`, above its other subviews.
  func attach(to view: NSView) {
    view.addSubview(self)
    NSLayoutConstraint.activate([
      leadingAnchor.constraint(equalTo: view.leadingAnchor),
      trailingAnchor.constraint(equalTo: view.trailingAnchor),
      bottomAnchor.constraint(equalTo: view.bottomAnchor),
      heightAnchor.constraint(equalToConstant: 6)
    ])
  }

  override func resetCursorRects() { addCursorRect(bounds, cursor: .frameResize(position: .bottom, directions: .all)) }

  override func mouseDown(with event: NSEvent) {
    guard let height = superview?.frame.height else { return }

    start = (NSEvent.mouseLocation.y, height)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start else { return }

    let screen = window?.screen?.visibleFrame.height ?? 800
    let height = min(max(start.height + start.mouse - NSEvent.mouseLocation.y, 200), screen - 80)
    UserDefaults.standard.set(Double(height), forKey: key)
    onChange()
  }

  override func mouseUp(with event: NSEvent) { start = nil }
}
