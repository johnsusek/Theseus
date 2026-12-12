import AppKit

/// The quick conversation's window: it floats over every app's windows, has no minimize or zoom button, and hides on Esc when
/// `hidesOnEscape` allows it. Text views answer Esc themselves, so the window looks at the key before they do.
final class QuickWindow: NSWindow {
  var hidesOnEscape: () -> Bool = { false }

  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    level = .floating
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    collectionBehavior.formUnion([.fullScreenNone, .moveToActiveSpace])
    standardWindowButton(.miniaturizeButton)?.isHidden = true
    standardWindowButton(.zoomButton)?.isHidden = true
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty, hidesOnEscape() { return orderOut(nil) }

    super.sendEvent(event)
  }
}
