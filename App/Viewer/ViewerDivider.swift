import AppKit

/// The handle over the rule above the Viewer's grid. Dragging it reports how far the pointer rose since the drag began.
final class ViewerDivider: NSView {
  var onBegin: () -> Void = {}
  var onDrag: (Double) -> Void = { _ in }
  private var startY = 0.0

  override func resetCursorRects() { addCursorRect(bounds, cursor: .rowResize) }

  override func mouseDown(with event: NSEvent) {
    startY = event.locationInWindow.y
    onBegin()
  }

  override func mouseDragged(with event: NSEvent) { onDrag(event.locationInWindow.y - startY) }
}
