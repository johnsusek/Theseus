import AppKit

/// The right panel of a project window, which holds the Viewer of the conversation on screen while that Viewer is shown attached, or
/// the Activity list in its place.
final class ViewerPanel: NSViewController {
  /// The Viewer's controls in the window's toolbar.
  let toolbar = ViewerToolbar()
  let activity = ActivityPanel()
  /// The path of the file the Viewer shows, above the panel.
  let fileBar = FileJumpBar()
  private(set) weak var viewer: ViewerViewController?
  /// The Activity list shows in place of the Viewer.
  var showsActivity = false {
    didSet {
      guard showsActivity != oldValue else { return }

      apply()
    }
  }

  /// Shows the path of the Viewer's file, or hides the bar while there is none or the Activity list shows.
  func refreshFileBar() {
    let wasHidden = fileBar.isHidden

    if let model = viewer?.viewer, !showsActivity {
      let fileView = viewer?.fileView
      fileBar.onPick = { [weak model] url in model?.show(.file(url)) }
      fileBar.onPickLine = { [weak fileView] line in fileView?.reveal(.line(line)) }
      fileBar.show(file: model.selected?.fileURL, project: model.conversation.project, notes: model.conversation.host.files?.notesNode?.url, markdown: model.selected?.kind == .file ? fileView?.markdownTextView : nil)
    } else {
      fileBar.show(file: nil, project: URL(filePath: "/"))
    }

    if fileBar.isHidden != wasHidden { viewer?.safeAreaChanged() }
  }

  override func loadView() {
    view = NSView()
    // The heading segment follows the caret and the headings as they're typed.
    NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged(_:)), name: NSTextView.didChangeSelectionNotification, object: nil)
    addChild(activity)
    activity.view.frame = view.bounds
    activity.view.autoresizingMask = [.width, .height]
    activity.view.isHidden = true
    view.addSubview(activity.view)
  }

  @objc private func selectionChanged(_ notification: Notification) {
    guard let textView = notification.object as? NSTextView, textView === viewer?.fileView.markdownTextView else { return }

    refreshFileBar()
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
      refreshFileBar()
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
    refreshFileBar()

    guard showsActivity, let window = view.window, let responder = window.firstResponder as? NSView, let viewer, responder.isDescendant(of: viewer.view) else { return }

    window.makeFirstResponder(activity.transcript.textView)
  }
}
