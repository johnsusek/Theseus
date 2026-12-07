import AppKit
import Quartz

/// Drives the shared Quick Look panel for one responder, as Finder does. The panel takes its controller from the responder chain, so
/// the responder overrides the panel-control methods and hands them here. A list's `items` are its selection: `refresh` after the
/// selection changes, and arrow keys typed in the panel go to `onKey` to move it.
@MainActor
final class QuickLook: NSObject {
  /// What the panel shows while this controls it.
  var items: () -> [any QLPreviewItem] = { [] }
  /// Where an item draws on screen, which the panel zooms from and back to.
  var sourceFrame: (any QLPreviewItem) -> NSRect? = { _ in nil }
  /// An arrow key typed in the panel while it shows a single item.
  var onKey: (NSEvent) -> Void = { _ in }
  private var shown: [any QLPreviewItem] = []
  private var isControlling = false

  var isShowing: Bool { isControlling && QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

  var accepts: Bool { !items().isEmpty }

  func begin(_ panel: QLPreviewPanel) {
    shown = items()
    isControlling = true
    panel.dataSource = self
    panel.delegate = self
  }

  func end(_ panel: QLPreviewPanel) {
    panel.dataSource = nil
    panel.delegate = nil
    shown = []
    isControlling = false
  }

  /// Shows `items` at `index`, with `responder` taking the keyboard so the panel picks it as its controller.
  func show(at index: Int = 0, from responder: NSResponder) {
    guard accepts, let panel = QLPreviewPanel.shared() else { return NSSound.beep() }

    (responder as? NSView)?.window?.makeFirstResponder(responder)

    if panel.isVisible {
      panel.updateController()
      refresh()
    } else {
      panel.makeKeyAndOrderFront(nil)
    }

    panel.currentPreviewItemIndex = min(index, max(shown.count - 1, 0))
  }

  func toggle(from responder: NSResponder) {
    guard !isShowing else { return close() }

    show(from: responder)
  }

  func close() {
    guard isShowing else { return }

    QLPreviewPanel.shared().orderOut(nil)
  }

  /// Shows `items` again while the panel is up.
  func refresh() {
    guard isShowing else { return }

    shown = items()
    QLPreviewPanel.shared().reloadData()
  }
}

extension QuickLook: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { shown.count }

  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { shown[index] }

  func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect { item.flatMap(sourceFrame) ?? .zero }

  /// Several items step with the panel's own arrows; a single item moves the list's selection, which the panel follows.
  func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
    guard let event, event.type == .keyDown, shown.count <= 1, (123...126).contains(event.keyCode) else { return false }

    onKey(event)
    return true
  }
}
