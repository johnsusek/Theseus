import AppKit

/// The helper is never the active app, so it has no key window for the app to hand a key press to. Key events go to the window they
/// name, or to the sheet or popover open over it.
final class HelperApplication: NSApplication {
  /// The subtype of the event posted behind a right click, which arrives once the click is handled and any menu it opened has closed.
  static let markerSubtype: Int16 = 1
  /// Runs when the marker arrives.
  var onMarker: () -> Void = {}

  /// Controls draw without their accent color in an app that is not active.
  override var isActive: Bool { true }

  /// An alert activates its app as it opens, which would take the front from Theseus and park the helper window with the alert.
  override func activate(ignoringOtherApps flag: Bool) {}
  override func activate() {}

  override func sendEvent(_ event: NSEvent) {
    if event.type == .applicationDefined, event.subtype.rawValue == Self.markerSubtype { return onMarker() }

    guard [.keyDown, .keyUp].contains(event.type), let window = event.window as? HelperWindow else { return super.sendEvent(event) }

    (attachedWindow ?? window).press(event)
  }

  /// The frontmost sheet or popover, which takes the keys the tab sends while it is open.
  var attachedWindow: NSWindow? {
    NSWindow.windowNumbers(options: [])?.lazy.compactMap { self.window(withWindowNumber: $0.intValue) }.first { $0.isVisible && ($0.sheetParent != nil || $0.parent != nil) }
  }
}

/// The helper window is never seen, so it claims key status to keep focus rings, carets and text input working. It never takes key
/// status for real, which would take it from the Theseus window it sits over.
final class HelperWindow: NSWindow {
  override var isKeyWindow: Bool { true }
  override var canBecomeKey: Bool { false }
}

extension NSWindow {
  private static let editing: [String: Selector] = [
    "a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:)), "v": #selector(NSText.paste(_:)), "z": Selector(("undo:")), "Z": Selector(("redo:"))
  ]

  /// Hands a key press to the window, as the app would: a key equivalent first, then the editing commands a menu bar would have carried.
  func press(_ event: NSEvent) {
    guard event.type == .keyDown, event.modifierFlags.contains(.command) else { return sendEvent(event) }

    if performKeyEquivalent(with: event) { return }

    let characters = event.charactersIgnoringModifiers ?? ""

    if let command = Self.editing[event.modifierFlags.contains(.shift) ? characters.uppercased() : characters], firstResponder?.tryToPerform(command, with: nil) == true { return }

    sendEvent(event)
  }
}
