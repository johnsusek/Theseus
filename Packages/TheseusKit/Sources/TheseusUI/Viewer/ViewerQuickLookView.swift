import AppKit
import Quartz
import TheseusCore

/// A Quick Look view belongs to one file in one window. Once closed, it cannot accept another item.
final class ViewerQuickLookView: NSView {
  private var url: URL?
  private var preview: QLPreviewView? { subviews.first as? QLPreviewView }

  func show(_ url: URL) {
    if self.url == url, let preview, let window, preview.window === window {
      preview.refreshPreviewItem()
      return
    }

    self.url = url
    mountPreview()
  }

  func clear() {
    url = nil
    removePreview()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow !== window { removePreview() }

    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()

    if subviews.isEmpty { mountPreview() }
  }

  private func mountPreview() {
    removePreview()
    guard let url, window != nil else { return }
    guard let preview = QLPreviewView(frame: bounds, style: .normal) else {
      let placeholder = ViewerPlaceholder()

      log.error("Could not create a Quick Look preview for \(url.path, privacy: .private)")
      placeholder.show(symbol: "doc.questionmark", title: String(localized: .Components.viewerFileUnreadable(path: url.lastPathComponent)), detail: displayPath(url.path, abbreviated: false))
      placeholder.frame = bounds
      placeholder.autoresizingMask = [.width, .height]
      addSubview(placeholder)
      return
    }

    preview.shouldCloseWithWindow = false
    preview.autoresizingMask = [.width, .height]
    addSubview(preview)
    preview.previewItem = url as NSURL
  }

  private func removePreview() {
    preview?.close()
    subviews.first?.removeFromSuperview()
  }
}
