import AppKit

/// A handle along an edge of the Viewer's grid. Dragging it reports how far the pointer moved since the drag began.
final class ViewerResizeHandle: NSView {
  var onBegin: () -> Void = {}
  var onDrag: (NSSize) -> Void = { _ in }
  private let cursor: NSCursor
  private var start = NSPoint.zero

  init(cursor: NSCursor) {
    self.cursor = cursor
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerResizeHandle is built in code") }

  override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }

  override func mouseDown(with event: NSEvent) {
    start = event.locationInWindow
    onBegin()
  }

  override func mouseDragged(with event: NSEvent) { onDrag(NSSize(width: event.locationInWindow.x - start.x, height: event.locationInWindow.y - start.y)) }
}
