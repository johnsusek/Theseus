import AppKit

/// An applet's Claude panel. It never activates the agent, so typing in it leaves the applet the active app and the menu bar the
/// applet's. It floats over the applet, becomes key and never main, and hides on Esc when `hidesOnEscape` allows it.
final class AppletPanel: NSPanel {
  var hidesOnEscape: () -> Bool = { false }
  /// Esc or the close button hid the panel.
  var onHide: () -> Void = {}

  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600), styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
    isFloatingPanel = true
    hidesOnDeactivate = false
    canHide = false
    becomesKeyOnlyIfNeeded = false
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    collectionBehavior.formUnion([.fullScreenAuxiliary, .moveToActiveSpace])
  }

  override var canBecomeKey: Bool { true }

  override var canBecomeMain: Bool { false }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty, hidesOnEscape() { return onHide() }

    super.sendEvent(event)
  }
}
