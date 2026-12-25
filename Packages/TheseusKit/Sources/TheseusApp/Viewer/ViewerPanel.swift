import AppKit

/// The right panel of a project window, or the Viewer window's content, which holds the Viewer of the conversation on screen while
/// that Viewer is shown there.
final class ViewerPanel: NSViewController {
  /// The Viewer's controls in the window's toolbar.
  let toolbar = ViewerToolbar()
  /// The path of the file the Viewer shows, above the panel.
  let fileBar = FileJumpBar()
  private(set) weak var viewer: ViewerViewController?
  /// What the Viewer window shows while it holds no Viewer.
  private let watermark = NSImageView()
  /// The panel is the Viewer window's, which shows the watermark while it holds no Viewer.
  var showsWatermark = false

  /// The Markdown text view in the file bar, whose caret and headings its last segment follows as they're typed.
  private weak var watchedText: NSTextView?

  /// Shows the path of the Viewer's file, or hides the bar while there is none.
  func refreshFileBar() {
    let wasHidden = fileBar.isHidden
    var markdown: NSTextView?

    if let model = viewer?.viewer {
      let fileView = viewer?.fileView
      markdown = model.selected?.kind == .file ? fileView?.markdownTextView : nil
      fileBar.onPick = { [weak model] url in model?.show(.file(url)) }
      fileBar.onPickLine = { [weak fileView] line in fileView?.reveal(.line(line)) }
      fileBar.show(file: model.selected?.fileURL, project: model.conversation.project, folders: model.conversation.projectWindow.files?.folders ?? [], markdown: markdown)
    } else {
      fileBar.show(file: nil, project: URL(filePath: "/"))
    }

    if markdown !== watchedText {
      NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: nil)
      watchedText = markdown

      if let markdown { NotificationCenter.default.addObserver(self, selector: #selector(selectionChanged(_:)), name: NSTextView.didChangeSelectionNotification, object: markdown) }
    }

    if fileBar.isHidden != wasHidden { viewer?.safeAreaChanged() }
  }

  override func loadView() {
    view = NSView()
    watermark.image = NSImage(systemSymbolName: "inset.filled.righthalf.rectangle", accessibilityDescription: nil)
    watermark.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 96, weight: .ultraLight)
    watermark.contentTintColor = .quaternaryLabelColor
    watermark.setAccessibilityElement(false)
    watermark.translatesAutoresizingMaskIntoConstraints = false
    watermark.isHidden = !showsWatermark
    view.addSubview(watermark)

    NSLayoutConstraint.activate([
      watermark.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      watermark.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
    ])
  }

  @objc private func selectionChanged(_ notification: Notification) { refreshFileBar() }

  /// Takes `controller`'s view from wherever it was, or empties the panel for nil.
  func show(_ controller: ViewerViewController?) {
    loadViewIfNeeded()

    if let viewer, viewer !== controller, viewer.parent === self {
      viewer.view.removeFromSuperview()
      viewer.removeFromParent()
    }

    viewer = controller
    watermark.isHidden = !showsWatermark || controller != nil

    guard let controller else {
      toolbar.controller = nil
      toolbar.content = .tabs
      toolbar.markdownSource = nil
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
    view.addSubview(controller.view)
    controller.toolbar = toolbar
    toolbar.controller = controller
    refreshFileBar()
    // The view arrives from a window with another safe area, which AppKit does not lay it out again for.
    controller.safeAreaChanged()
    controller.refresh()
  }
}
