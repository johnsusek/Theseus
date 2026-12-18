import AppKit
import SwiftUI

/// Tells the runner which window shows a scene, so Claude's tools find the views they read, draw and send input to.
struct SceneAnchor: NSViewRepresentable {
  let scene: String

  func makeNSView(context: Context) -> AnchorView { AnchorView(scene: scene) }

  func updateNSView(_ view: AnchorView, context: Context) {}
}

final class AnchorView: NSView {
  let scene: String

  init(scene: String) {
    self.scene = scene
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("AnchorView is built in code") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window else { return }

    SceneTools.tools(for: scene).window = window
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
