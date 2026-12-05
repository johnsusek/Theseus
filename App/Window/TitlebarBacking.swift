import AppKit

/// Backs the title bar over the conversation and Viewer with the title bar material, like Safari's toolbar.
final class TitlebarBacking: NSVisualEffectView {
  init() {
    super.init(frame: .zero)
    material = .titlebar
    blendingMode = .behindWindow
    state = .followsWindowActiveState
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("TitlebarBacking is built in code") }

  /// Clicks pass through to the window's title bar.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
