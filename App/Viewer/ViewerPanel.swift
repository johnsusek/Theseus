import AppKit

/// The right panel of a project window, which holds the Viewer of the conversation on screen while that Viewer is shown attached.
final class ViewerPanel: NSViewController {
  /// The Viewer's controls in the window's toolbar.
  let toolbar = ViewerToolbar()

  override func loadView() { view = NSView() }

  /// Takes `controller`'s view from wherever it was, or empties the panel for nil.
  func show(_ controller: ViewerViewController?) {
    for old in children where old !== controller {
      old.view.removeFromSuperview()
      old.removeFromParent()
    }

    guard let controller else {
      toolbar.controller = nil
      toolbar.content = .address
      return
    }
    guard controller.parent !== self else { return }

    controller.removeFromParent()
    controller.view.removeFromSuperview()
    addChild(controller)
    controller.view.frame = view.bounds
    controller.view.autoresizingMask = [.width, .height]
    controller.view.translatesAutoresizingMaskIntoConstraints = true
    view.addSubview(controller.view)
    controller.toolbar = toolbar
    toolbar.controller = controller
    controller.refresh()
  }
}
