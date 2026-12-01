import AppKit
import WebKit

/// A web view whose context menu starts with the Viewer's items, above WebKit's own.
final class ViewerWebView: WKWebView {
  var menuItems: () -> [NSMenuItem] = { [] }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)

    let items = menuItems()
    guard !items.isEmpty else { return }

    if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }

    for item in items.reversed() { menu.insertItem(item, at: 0) }
  }
}
