import AppKit

/// The right panel of a project window, which holds the Viewer of the conversation on screen while that Viewer is shown attached.
final class ViewerPanel: NSViewController {
  override func loadView() { view = NSView() }

  /// Takes `controller`'s view from wherever it was, or empties the panel for nil.
  func show(_ controller: NSViewController?) {
    for old in children where old !== controller {
      old.view.removeFromSuperview()
      old.removeFromParent()
    }

    guard let controller, controller.parent !== self else { return }

    controller.removeFromParent()
    controller.view.removeFromSuperview()
    addChild(controller)
    controller.view.frame = view.bounds
    controller.view.autoresizingMask = [.width, .height]
    controller.view.translatesAutoresizingMaskIntoConstraints = true
    view.addSubview(controller.view)
  }
}
