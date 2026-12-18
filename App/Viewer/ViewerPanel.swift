import AppKit

/// The right panel of a project window, which holds the Viewer of the conversation on screen while that Viewer is shown attached, or
/// the Activity list in its place.
final class ViewerPanel: NSViewController {
  /// The Viewer's controls in the window's toolbar.
  let toolbar = ViewerToolbar()
  let activity = ActivityPanel()
  private(set) weak var viewer: ViewerViewController?
  /// The Activity list shows in place of the Viewer.
  var showsActivity = false {
    didSet {
      guard showsActivity != oldValue else { return }

      apply()
    }
  }

  override func loadView() {
    view = NSView()
    addChild(activity)
    activity.view.frame = view.bounds
    activity.view.autoresizingMask = [.width, .height]
    activity.view.isHidden = true
    view.addSubview(activity.view)
  }

  /// Takes `controller`'s view from wherever it was, or empties the panel for nil.
  func show(_ controller: ViewerViewController?) {
    loadViewIfNeeded()

    if let viewer, viewer !== controller, viewer.parent === self {
      viewer.view.removeFromSuperview()
      viewer.removeFromParent()
    }

    viewer = controller

    guard let controller else {
      toolbar.controller = nil
      toolbar.content = .tabs
      return
    }
    guard controller.parent !== self else { return }

    controller.removeFromParent()
    controller.view.removeFromSuperview()
    addChild(controller)
    controller.view.frame = view.bounds
    controller.view.autoresizingMask = [.width, .height]
    controller.view.translatesAutoresizingMaskIntoConstraints = true
    view.addSubview(controller.view, positioned: .below, relativeTo: activity.view)
    controller.toolbar = toolbar
    toolbar.controller = controller
    apply()
    controller.refresh()
  }

  /// Shows the Activity list or the Viewer, and the toolbar items that act on the one showing. A Viewer that held the keyboard hands
  /// it to the Activity list.
  private func apply() {
    activity.view.isHidden = !showsActivity
    toolbar.showsActivity = showsActivity

    guard showsActivity, let window = view.window, let responder = window.firstResponder as? NSView, let viewer, responder.isDescendant(of: viewer.view) else { return }

    window.makeFirstResponder(activity.transcript.textView)
  }
}
