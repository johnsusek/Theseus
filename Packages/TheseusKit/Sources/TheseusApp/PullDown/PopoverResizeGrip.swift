import AppKit

/// A strip along one edge of a list popover. Dragging the bottom strip sets how tall the popover may grow, and dragging a side strip
/// sets how wide it is, saved under `key`; the popover still shrinks to fit fewer rows.
final class PopoverResizeGrip: NSView {
  enum Edge { case bottom, leading, trailing }

  let edge: Edge
  let key: String
  /// Runs as the size changes, so the popover can fit itself again.
  var onChange: () -> Void = {}
  private let fallback: CGFloat
  private var start: (mouse: NSPoint, size: CGFloat)?

  /// The width, or the tallest the popover grows.
  var value: CGFloat {
    let saved = UserDefaults.standard.double(forKey: key)
    return saved > 0 ? saved : fallback
  }

  init(edge: Edge, key: String, fallback: CGFloat) {
    self.edge = edge
    self.key = key
    self.fallback = fallback
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("PopoverResizeGrip is built in code") }

  /// The popover height that shows `rows` points of `scroll`'s rows without scrolling, up to the limit. Once laid out it measures
  /// everything around the rows, the scroll view's insets included; before that it counts the views' fitting height.
  func height(rows: CGFloat, in scroll: NSScrollView) -> CGFloat {
    guard let view = scroll.superview else { return value }

    let insets = scroll.contentInsets
    let chrome = scroll.frame.height > 0 ? view.frame.height - scroll.contentView.bounds.height + insets.top + insets.bottom : view.fittingSize.height
    return min(chrome + max(rows + 10, 100), value)
  }

  /// Pins the grip to its edge of `view`, above its other subviews.
  func attach(to view: NSView) {
    view.addSubview(self)

    switch edge {
    case .bottom:
      NSLayoutConstraint.activate([
        leadingAnchor.constraint(equalTo: view.leadingAnchor),
        trailingAnchor.constraint(equalTo: view.trailingAnchor),
        bottomAnchor.constraint(equalTo: view.bottomAnchor),
        heightAnchor.constraint(equalToConstant: 6)
      ])
    case .leading, .trailing:
      let side = edge == .leading ? leadingAnchor.constraint(equalTo: view.leadingAnchor) : trailingAnchor.constraint(equalTo: view.trailingAnchor)
      NSLayoutConstraint.activate([
        side,
        topAnchor.constraint(equalTo: view.topAnchor),
        bottomAnchor.constraint(equalTo: view.bottomAnchor),
        widthAnchor.constraint(equalToConstant: 4)
      ])
    }
  }

  override func resetCursorRects() {
    let position: NSCursor.FrameResizePosition = switch edge {
    case .bottom: .bottom
    case .leading: userInterfaceLayoutDirection == .rightToLeft ? .right : .left
    case .trailing: userInterfaceLayoutDirection == .rightToLeft ? .left : .right
    }
    addCursorRect(bounds, cursor: .frameResize(position: position, directions: .all))
  }

  override func mouseDown(with event: NSEvent) {
    guard let size = superview?.frame.size else { return }

    start = (NSEvent.mouseLocation, edge == .bottom ? size.height : size.width)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start else { return }

    let mouse = NSEvent.mouseLocation
    let screen = window?.screen?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
    let size: CGFloat

    switch edge {
    case .bottom:
      size = min(max(start.size + start.mouse.y - mouse.y, 200), screen.height - 80)
    case .leading, .trailing:
      // The popover stays centered on its button, so each side moves half as far as the width changes.
      let rightward = (mouse.x - start.mouse.x) * 2
      let grows = (edge == .trailing) == (userInterfaceLayoutDirection == .leftToRight)
      size = min(max(start.size + (grows ? rightward : -rightward), 240), screen.width - 80)
    }

    UserDefaults.standard.set(Double(size), forKey: key)
    onChange()
  }

  override func mouseUp(with event: NSEvent) { start = nil }
}
