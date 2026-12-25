import AppKit
import TheseusCore

/// Keeps a window's frame in the defaults under its name, and puts it back. AppKit's frame autosave moves a window saved on a second
/// display onto the main one at launch, so the frame is kept as a plain rect instead.
@MainActor public final class SavedFrame: NSObject {
  private weak var window: NSWindow?
  private let key: String
  private var isSaving = false

  public init(_ window: NSWindow, name: String) {
    self.window = window
    key = "WindowFrame \(name)"
  }

  /// Puts the window at its saved frame, and from then on saves the frame as the window moves or resizes, so the sizing a window goes
  /// through while it is built is not saved. Returns false when nothing is saved or the frame is on no screen.
  public func restore() -> Bool {
    guard let window else { return false }

    if !isSaving {
      isSaving = true

      for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
        NotificationCenter.default.addObserver(self, selector: #selector(save), name: name, object: window)
      }
    }

    guard let saved = UserDefaults.standard.string(forKey: key) else { return false }

    let frame = onScreen(NSRectFromString(saved), screens: NSScreen.screens.map(\.visibleFrame))
    guard !frame.isEmpty else { return false }

    window.setFrame(frame, display: false)
    return true
  }

  @objc private func save() {
    guard let window else { return }

    UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: key)
  }
}
