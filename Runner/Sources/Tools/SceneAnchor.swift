import AppKit
import SwiftUI

/// Tells the runner which window shows a scene, so Claude's tools find the views they read, draw and send input to.
struct SceneAnchor: NSViewRepresentable {
  let scene: String

  func makeNSView(context: Context) -> AnchorView { AnchorView(scene: scene) }

  func updateNSView(_ view: AnchorView, context: Context) {}

  static func dismantleNSView(_ view: AnchorView, coordinator: ()) { view.detach() }
}

final class AnchorView: NSView {
  private let scene: String
  private let tools = SceneTools()

  init(scene: String) {
    self.scene = scene
    super.init(frame: .zero)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("AnchorView is built in code") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    detach()

    if let window { tools.attach(to: window, scene: scene) }
  }

  func detach() { tools.detach(from: scene) }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
