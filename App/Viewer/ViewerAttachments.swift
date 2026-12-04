import AppKit

/// The prompt's Attachments popover: the pages and files the conversation showed, in the Viewer's icon grid. Choosing one shows it in
/// the Viewer and closes the popover; Space shows a file in Quick Look, which follows the arrow keys while it is open.
final class ViewerAttachmentsController: NSViewController {
  /// The most icons a row holds before the grid wraps.
  private static let columns = 5.0
  let strip = ViewerStrip()
  private unowned let viewer: Viewer

  init(viewer: Viewer) {
    self.viewer = viewer
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ViewerAttachmentsController is built in code") }

  override func loadView() {
    view = strip
    strip.onChoose = { [unowned self] id in
      viewer.present(id)
      viewer.show()
      viewer.attachments.popover?.close()
    }
    strip.onSpace = { [unowned self] id in
      guard let url = fileURL(id) else { return NSSound.beep() }

      if viewer.viewController.isQuickLooking(url) { return viewer.viewController.closeQuickLook() }

      viewer.viewController.quickLook(url)
    }
    strip.onPresent = { [unowned self] id in
      guard viewer.viewController.isQuickLookShown, let url = fileURL(id) else { return }

      viewer.viewController.quickLook(url)
    }
    strip.menuForItem = { [unowned self] id in
      let menu = NSMenu()

      menu.items = viewer.menuItems(for: id)
      return menu
    }
    refresh()
  }

  /// Shows the items and fits the popover to them, up to five icons wide and three rows tall.
  func refresh() {
    guard isViewLoaded else { return }

    strip.show(viewer.attachedItems, selected: viewer.selectedId, thumbnails: viewer.thumbnails)

    let width = min(strip.fittedWidth, 2 * ViewerStrip.sideInset + ViewerStrip.settings.itemWidth * Self.columns + 1)
    let size = NSSize(width: width, height: strip.fittedHeight(forWidth: width))

    if preferredContentSize != size { preferredContentSize = size }
  }

  private func fileURL(_ id: String) -> URL? {
    viewer.attachedItems.first { $0.id == id && $0.kind == .file }.map { URL(filePath: $0.address) }
  }

  /// The popover takes the keyboard, so its selection draws in the accent color and the keys reach the grid.
  override func viewDidAppear() {
    super.viewDidAppear()
    strip.selectFirstIfNone()
    view.window?.makeKey()
    view.window?.makeFirstResponder(strip.collection)
  }

  /// Quick Look points at a thumbnail that is about to go away.
  override func viewWillDisappear() {
    super.viewWillDisappear()
    viewer.viewController.closeQuickLook()
  }
}
